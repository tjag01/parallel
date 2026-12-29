#!/usr/bin/env bash
# tests/smoke.sh: an end-to-end check of cc-parallel with a stub `claude`, in a throwaway HOME and tmux server.
# Needs tmux and git. Run from the repo root: bash tests/smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-smoke.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }  # physical: macOS TMPDIR is /var/..., a link to /private/var/..., and cc-parallel resolves its own path
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp   # a socket path is capped at ~100 bytes: a long TMPDIR (macOS's) uses /tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpt.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR
# 
export XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$WORK/bin"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-40}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
# The same on GNU (Linux, WSL) and BSD (macOS) tools:
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
ago() { local e=$(( $(date +%s) - $1 )); date -d "@$e" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$e" +%Y%m%d%H%M.%S; }  # touch -t, N s ago
sed_i() { local f="${*: -1}"; sed "${@:1:$#-1}" "$f" >"$f.new" && mv "$f.new" "$f"; }   # sed -i
finish() { tmux kill-server 2>/dev/null; for s in "$TMUX_TMPDIR"/tmux-*/*; do tmux -S "$s" kill-server 2>/dev/null; done; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT

# A stub claude: records its arguments, then echoes every line it is sent; "/exit" ends it. tmux names a pane after
# its process, from argv[0] on Linux but from the executable's own name on macOS, so the stub runs under a copy of
# bash that is itself named claude.
mkdir -p "$WORK/stub"; cp "$(command -v bash)" "$WORK/stub/claude"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$WORK/stub/claude" "$WORK/stub/claude.sh" >"$WORK/bin/claude"
cat >"$WORK/stub/claude.sh" <<'EOF'
printf '%s\n' "$@" >"$HOME/claude-args-$CC_PARALLEL_LANE"
for _ in $(seq 1 80); do echo; done   # a session's own output scrolls the last one's prompts out of the relay's view
while IFS= read -r line; do
  printf '%s\n' "$line" >>"$HOME/claude-input-$CC_PARALLEL_LANE"
  if [ "$line" = "/exit" ] && [ -e "$HOME/stuck-$CC_PARALLEL_LANE" ]; then continue; fi   # a session slow to exit
  if [ "$line" = "/exit" ]; then
    if [ -e "$HOME/dialog-$CC_PARALLEL_LANE" ]; then   # as Claude Code does when background work is still running
      printf 'Background work is running\n  1. Exit and stop tasks\n  2. Move to background and exit\n  3. Stay\n Enter to confirm\n'
      while IFS= read -r -n1 c; do printf 'dialog-key %s\n' "$c" >>"$HOME/claude-input-$CC_PARALLEL_LANE"; [ "$c" = 1 ] && exit 0; done
    fi
    if [ -e "$HOME/feedback-$CC_PARALLEL_LANE" ]; then   # as Claude Code does when it holds an unsent feedback draft
      printf 'You have 1 unsent feedback draft\n  Enter to review & send · Esc to discard and exit\n'
      while IFS= read -r -n1 c; do
        if [ "$c" = $'\e' ]; then printf 'feedback-key ESC\n' >>"$HOME/claude-input-$CC_PARALLEL_LANE"; exit 0; fi
        if [ -z "$c" ]; then printf 'feedback-key ENTER\n' >>"$HOME/claude-input-$CC_PARALLEL_LANE"; exit 0; fi
      done
    fi
    exit 0
  fi
done
EOF
chmod +x "$WORK/bin/claude"
export PATH="$WORK/bin:$PATH"

# A repo with one commit.
R="$WORK/repo"; git init -q -b main "$R"; git -C "$R" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init

"$CCP" init --repo "$R" --lanes 6 >/dev/null
printf 'POLL=1\nCLAUDE_BIN=%q\nBUDGET_CHECK=100000\n' "$WORK/bin/claude" >>"$XDG_CONFIG_HOME/cc-parallel/config"   # the main relay checks caps once, at its start
printf 'HOLD_MIN_FREE_MB=\n' >>"$XDG_CONFIG_HOME/cc-parallel/config"   # init sets it for six lanes; launches here do not wait 30 s apart
check "init makes six lanes (one checkout and five worktrees)" test "$(git -C "$R" worktree list | wc -l)" -eq 6
check "init writes the four kickoff templates" test "$(ls "$XDG_CONFIG_HOME/cc-parallel/kickoff" | wc -l)" -eq 4

"$CCP" up >/dev/null
check "up makes the session with a relay window and six lane windows" test "$(tmux list-windows -t parallel | wc -l)" -eq 7
check "up starts the relay" wait_for "[ -f '$XDG_STATE_HOME/cc-parallel/relay/log/heartbeat' ]"

tmux new-window -d -t parallel -n relay; tmux new-window -d -t parallel -n A   # duplicate names, as a real session collects
check "up copes with two windows of one name" bash -c "'$CCP' up 2>&1 | grep -qv \"can't find\""

printf '# T1 · first task\nDo the thing.\n' >"$HOME/Downloads/t1.md"
"$CCP" queue A t1.md opus task >/dev/null
check "a queued launch starts Claude Code in lane A" wait_for "[ -f '$HOME/claude-args-A' ]"
check "the launch passes the model" grep -qx opus "$HOME/claude-args-A"
check "the launch passes the hooks through --settings" grep -q '"Stop"' "$HOME/claude-args-A"
check "the kickoff names the file and the code" grep -q "\[T1 · lane A\] Read $HOME/Downloads/t1.md" "$HOME/claude-args-A"
check "the status line names the sprint from its heading" grep -qx 'Opus 5.5 · T1 first task' "$XDG_STATE_HOME/cc-parallel/status/A.label"
wait_for "[ \"\$(tmux display-message -p -t parallel:1 '#{pane_current_command}')\" = claude ]"

tmux copy-mode -t parallel:1   # as if someone scrolled lane A back in the wall
printf 'A ruling.\n' >"$HOME/Downloads/r1.md"
"$CCP" send A r1.md >/dev/null
check "send types the checked line into the running session, even from copy mode" wait_for "grep -q 'Read $HOME/Downloads/r1.md whole (sha256 starts' '$HOME/claude-input-A' 2>/dev/null"

printf 'r1.md deadbeef\n' >"$XDG_STATE_HOME/cc-parallel/relay/inbox/A-20260101T000000-relay.txt"
check "a relay file with the wrong sha256 is rejected" wait_for "[ -f '$XDG_STATE_HOME/cc-parallel/relay/rejected/A-20260101T000000-relay.txt' ]"
printf 'r1.md 12345678; rm -rf ~\n' >"$XDG_STATE_HOME/cc-parallel/relay/inbox/A-20260101T000001-relay.txt"
check "a relay file with shell characters is rejected" wait_for "[ -f '$XDG_STATE_HOME/cc-parallel/relay/rejected/A-20260101T000001-relay.txt' ]"
printf 'r1.md %s\n' "$(sha256 "$HOME/Downloads/r1.md" | cut -c1-8)" >"$XDG_STATE_HOME/cc-parallel/relay/inbox/Q-20260101T000002-relay.txt"
check "a relay file for an unknown lane is rejected" wait_for "[ -f '$XDG_STATE_HOME/cc-parallel/relay/rejected/Q-20260101T000002-relay.txt' ]"

printf '# T2 · second task\n' >"$HOME/Downloads/t2.md"
"$CCP" queue A t2.md sonnet task --exit >/dev/null
check "--exit sends /exit to a busy lane, then launches" wait_for "grep -qx sonnet '$HOME/claude-args-A' 2>/dev/null" 80
check "the /exit reached the session" grep -qx /exit "$HOME/claude-input-A"
check "the kickoff tells the agent how to mark its task done" grep -q "cc-parallel done T2" "$HOME/claude-args-A"

printf '# T3 · follow-on\n' >"$HOME/Downloads/t3.md"
"$CCP" queue A t3.md opus task --after-done >/dev/null
sleep 4
check "an --after-done launch waits while the lane has not run done" grep -qx sonnet "$HOME/claude-args-A"
check "the relay logs why it is holding" grep -q "HOLD A-.*has not run cc-parallel done" "$XDG_STATE_HOME/cc-parallel/relay/log/relay.log"
check "the relay logs a hold once, not on every poll" test "$(grep -c "HOLD A-.*has not run cc-parallel done" "$XDG_STATE_HOME/cc-parallel/relay/log/relay.log")" -eq 1
CC_PARALLEL_LANE=A CC_PARALLEL_STATUS="$XDG_STATE_HOME/cc-parallel/status" "$CCP" "done" T2 >/dev/null
check "done lets the follow-on start: /exit, then the launch" wait_for "grep -q 'T3 · lane A' '$HOME/claude-args-A' 2>/dev/null" 80
touch "$HOME/dialog-A"
printf '# T4 · after a dialog\n' >"$HOME/Downloads/t4.md"
"$CCP" queue A t4.md opus task --exit >/dev/null
check "the relay answers Claude Code's exit dialog with 1, then launches" wait_for "grep -q 'T4 · lane A' '$HOME/claude-args-A' 2>/dev/null" 80
check "the dialog got exactly the key 1" grep -qx 'dialog-key 1' "$HOME/claude-input-A"
rm -f "$HOME/dialog-A"
touch "$HOME/feedback-A"
printf '# T5 · after a feedback-draft prompt\n' >"$HOME/Downloads/t5.md"
"$CCP" queue A t5.md opus task --exit >/dev/null
check "the relay answers Claude Code's feedback-draft prompt with Esc, then launches" wait_for "grep -q 'T5 · lane A' '$HOME/claude-args-A' 2>/dev/null" 80
check "the feedback-draft prompt got Esc, never Enter" bash -c "grep -qx 'feedback-key ESC' '$HOME/claude-input-A' && ! grep -q 'feedback-key ENTER' '$HOME/claude-input-A'"
rm -f "$HOME/feedback-A"

# A launch file rewritten while its launch is held is refused, and the log says what changed and how to re-queue.
RL="$XDG_STATE_HOME/cc-parallel/relay/log/relay.log"
printf '# T6 · rewritten while held\n' >"$HOME/Downloads/t6.md"; s6a="$(sha256 "$HOME/Downloads/t6.md" | cut -c1-8)"
"$CCP" queue A t6.md opus task --after-done >/dev/null
wait_for "grep -q 'HOLD A-.*t6\|HOLD A-.*has not run cc-parallel done' '$RL'"; sleep 2
printf '# T6 · rewritten while held, v2\n' >"$HOME/Downloads/t6.md"; s6b="$(sha256 "$HOME/Downloads/t6.md" | cut -c1-8)"
check "a held launch whose file was rewritten is rejected" wait_for "grep -q 'REJECT A-.*t6.md changed after it was queued' '$RL'"
check "the rejection shows both sha prefixes" grep -q "queued sha $s6a, now $s6b" "$RL"
check "the rejection gives the exact re-queue command" grep -q "re-queue: cc-parallel queue A t6.md opus task --after-done\$" "$RL"
check "nothing of the rewritten file was launched" bash -c "! grep -q 'T6 · ' '$HOME/claude-args-A'"   # the heading: the paths in there hold a random folder name
"$CCP" queue A t6.md opus task --after-done >/dev/null
CC_PARALLEL_LANE=A CC_PARALLEL_STATUS="$XDG_STATE_HOME/cc-parallel/status" "$CCP" "done" T5 >/dev/null
check "the re-queued launch starts with the new text" wait_for "grep -q 'T6 · lane A' '$HOME/claude-args-A' 2>/dev/null" 80

# Rewritten after it was armed (done consumed, /exit sent): its markers go too and the done marker comes back.
touch "$HOME/stuck-A"
printf '# T7 · rewritten once armed\n' >"$HOME/Downloads/t7.md"
"$CCP" queue A t7.md opus task --after-done >/dev/null
CC_PARALLEL_LANE=A CC_PARALLEL_STATUS="$XDG_STATE_HOME/cc-parallel/status" "$CCP" "done" T6 >/dev/null
wait_for "grep -q 'EXIT sent to A for A-.*t7\|EXIT sent to A' '$RL' && ls '$XDG_STATE_HOME/cc-parallel/relay/inbox'/.exit-sent-* >/dev/null 2>&1" 40
printf '# T7 · rewritten once armed, v2\n' >"$HOME/Downloads/t7.md"
check "an armed launch whose file was rewritten is rejected" wait_for "grep -q 'REJECT A-.*t7.md changed after it was queued' '$RL'"
# reject() logs REJECT first, then moves the markers and puts the done marker back: wait for those, as a slow machine (WSL) may not be there yet
check "its armed and exit-sent markers leave the inbox" wait_for "! ls '$XDG_STATE_HOME/cc-parallel/relay/inbox'/.armed-* '$XDG_STATE_HOME/cc-parallel/relay/inbox'/.exit-sent-* >/dev/null 2>&1" 20
check "the done marker it consumed is restored" wait_for "[ -e '$XDG_STATE_HOME/cc-parallel/status/A.done' ]" 20
rm -f "$HOME/stuck-A"
"$CCP" queue A t7.md opus task --after-done >/dev/null
check "the re-queued follow-on starts without a second done" wait_for "grep -q 'T7 · lane A' '$HOME/claude-args-A' 2>/dev/null" 80
# Markers whose launch file left the inbox some other way are swept out by the relay (every 12 polls).
IB="$XDG_STATE_HOME/cc-parallel/relay/inbox"
: >"$IB/.exit-sent-A-20261115T180921-launch.txt"; : >"$IB/.armed-B-20261115T180922-launch.txt"
check "the relay sweeps markers whose launch file is gone" wait_for "[ ! -e '$IB/.exit-sent-A-20261115T180921-launch.txt' ] && [ ! -e '$IB/.armed-B-20261115T180922-launch.txt' ] && [ -e '$XDG_STATE_HOME/cc-parallel/relay/rejected/.armed-B-20261115T180922-launch.txt' ]" 40
check "the sweep is logged" grep -q 'STALE .exit-sent-A-20261115T180921-launch.txt: its launch file A-20261115T180921-launch.txt is gone' "$RL"

# A relay line whose file is gone says so, and names the send command.
printf 'gone\n' >"$HOME/Downloads/r2.md"; s2="$(sha256 "$HOME/Downloads/r2.md" | cut -c1-8)"; rm -f "$HOME/Downloads/r2.md"
printf 'r2.md %s\n' "$s2" >"$XDG_STATE_HOME/cc-parallel/relay/inbox/A-20260101T000003-relay.txt"   # as if sent just before
check "a relay line for a removed file says the file is gone" wait_for "grep -q 'REJECT A-.*r2.md is gone from .*re-queue: cc-parallel send A r2.md\$' '$RL'"

check "the done marker is used once" test ! -e "$XDG_STATE_HOME/cc-parallel/status/A.done"
check "done outside a lane is refused" bash -c "! env -u CC_PARALLEL_LANE '$CCP' done 2>/dev/null"
check "done --lane marks a lane started some other way" bash -c "'$CCP' done --lane B Q9 >/dev/null && grep -q '^Q9 ' '$XDG_STATE_HOME/cc-parallel/status/B.done'"


sed_i "s|^# ON_CHANGE=.*|ON_CHANGE='echo \"\$LANE \$STATE\" >>\"\$HOME/changes\"'|" "$XDG_CONFIG_HOME/cc-parallel/config"
printf 'FREE\n' >"$WORK/hold"; printf 'HOLD_FILE=%q\n' "$WORK/hold" >>"$XDG_CONFIG_HOME/cc-parallel/config"
# The wake on lane events: a stub WAKE_CMD keeps each run's events file and notes overlapping runs.
cat >"$WORK/wake-stub" <<'EOF'
#!/bin/sh
d="$HOME/wakes"; mkdir -p "$d"
[ -e "$d/running" ] && echo overlap >>"$d/overlap"
: >"$d/running"
n=$(( $(cat "$d/count" 2>/dev/null || echo 0) + 1 ))
cp "$WAKE_EVENTS_FILE" "$d/run.$n"; date +%s >"$d/start.$n"; echo "lane=${CC_PARALLEL_LANE:-} attempt=${WAKE_ATTEMPT:-}" >"$d/env.$n"
sleep "$(cat "$d/sleep" 2>/dev/null || echo 0)"
echo "$n" >"$d/count"; rm -f "$d/running"
[ -e "$d/rc-once" ] && { rc="$(cat "$d/rc-once")"; rm -f "$d/rc-once"; exit "$rc"; }   # fail this run only
exit "$(cat "$d/rc" 2>/dev/null || echo 0)"
EOF
chmod +x "$WORK/wake-stub"
LE="$WORK/repo-lanes/e"; mkdir -p "$LE/target/q1-scratch/drafts"; : >"$LE/target/q1-scratch/drafts/STOP_QUESTIONS.md"   # an old stop
{ printf 'WAKE_CMD=%q\n' "$WORK/wake-stub"
  printf 'WAKE_LANE_GLOBS="STOP=target/q*-scratch/drafts/STOP_QUESTIONS.md PAUSED=target/q*-scratch/drafts/PAUSED.md"\n'
  printf 'WAKE_GLOBAL_GLOBS="REPORT=%s/Downloads/REPORT_*.md"\n' "$HOME"
  printf 'WAKE_QUIET_NAMES="PAUSED LESSON"\n'
  printf 'WAKE_BATCH_SLEEP=2\nWAKE_MIN_GAP=0\nWAKE_TIMEOUT=30\nWAKE_RETRIES=0\n'; } >>"$XDG_CONFIG_HOME/cc-parallel/config"   # retries: T12 on
kill "$(cat "$XDG_STATE_HOME/cc-parallel/relay/log/relay.pid")" 2>/dev/null; sleep 1
"$CCP" up >/dev/null
wait_for "grep -q 'START relay' '$XDG_STATE_HOME/cc-parallel/relay/log/relay.log'"
echo '{}' | CC_PARALLEL_LANE=B "$CCP" hook working; sleep 2
echo '{}' | CC_PARALLEL_LANE=B "$CCP" hook idle
check "the hook records the lane's state" grep -q '^idle ' "$XDG_STATE_HOME/cc-parallel/status/B"
check "ON_CHANGE runs when a lane turns idle" wait_for "grep -qx 'B idle' '$HOME/changes' 2>/dev/null" 40
check "status lists every lane" test "$("$CCP" status | grep -c '^[A-F] ')" -eq 6

# The machine-hold gate (HOLD_FILE): while its first line is not FREE, no launch starts (ground included, and no
# /exit is sent), relay lines still go, a missing file holds, and the MACHINE lines are logged but never paged.
RL="$XDG_STATE_HOME/cc-parallel/relay/log/relay.log"
check "the relay's START line names the hold file" grep -q "START relay .*hold file: $WORK/hold" "$RL"
check "the relay logs the machine as FREE" wait_for "grep -q 'MACHINE FREE' '$RL'"
printf ' HOLD \r\na build is running\r\n' >"$WORK/hold"
check "the relay logs MACHINE HOLD when the file says HOLD" wait_for "grep -q 'MACHINE HOLD: machine hold ($WORK/hold says HOLD)' '$RL'"
tmux send-keys -t parallel:F "CC_PARALLEL_LANE=F '$WORK/bin/claude'" Enter   # Claude Code running in lane F
wait_for "[ \"\$(tmux display-message -p -t parallel:F '#{pane_current_command}')\" = claude ]"
"$CCP" queue C t1.md opus ground >/dev/null
"$CCP" queue F t1.md opus task --exit >/dev/null
"$CCP" send F r1.md >/dev/null
sleep 4
check "under HOLD a queued launch (ground) does not start" test ! -e "$HOME/claude-args-C"
check "under HOLD the relay logs the machine hold once" test "$(grep -c "HOLD C-.*machine hold" "$RL")" -eq 1
check "under HOLD an --exit launch sends no /exit" bash -c "! grep -qx /exit '$HOME/claude-input-F'"
check "under HOLD a relay line is still typed" grep -q "Read $HOME/Downloads/r1.md whole" "$HOME/claude-input-F"
"$CCP" status >"$WORK/status-held.out" 2>&1
check "status: the machine hold and why" grep -q "^hold:   HOLD, launches wait: machine hold ($WORK/hold says HOLD)" "$WORK/status-held.out"
check "status: each held launch with the relay's reason" bash -c "grep -A1 '^  C-.*-launch.txt  t1.md opus ground' '$WORK/status-held.out' | grep -q 'held for [0-9]*[sm]: machine hold'"
check "status: still one line per lane" test "$(grep -c '^[A-F] ' "$WORK/status-held.out")" -eq 6
mv "$WORK/hold" "$WORK/hold.away"
check "a missing hold file holds, and says so" wait_for "grep -q 'HOLD C-.*hold missing or unreadable' '$RL'"
check "still no launch while the hold file is missing" test ! -e "$HOME/claude-args-C"
printf 'FREE\r\n' >"$WORK/hold"
check "on FREE the held launch starts" wait_for "[ -f '$HOME/claude-args-C' ]"
check "on FREE the held --exit launch goes too: /exit, then the launch" wait_for "grep -qx /exit '$HOME/claude-input-F' && grep -q 'T1 · lane F' '$HOME/claude-args-F' 2>/dev/null" 80
check "the relay logs MACHINE FREE again" test "$(grep -c 'MACHINE FREE' "$RL")" -eq 2
check "MACHINE lines are logged, not paged through ON_CHANGE" bash -c "! grep -qi machine '$HOME/changes'"

# The wake (WAKE_CMD): T1-T11 of the design, with the stub above.
WL="$XDG_STATE_HOME/cc-parallel/relay/log/wake.log"; WK="$HOME/wakes"; PEND="$XDG_STATE_HOME/cc-parallel/wake/pending"
runs() { cat "$WK/count" 2>/dev/null || echo 0; }
runs_are() { wait_for "[ \"\$(cat '$WK/count' 2>/dev/null || echo 0)\" = $1 ] && [ ! -d '$XDG_STATE_HOME/cc-parallel/wake/batch.d' ]" "${2:-60}"; }   # and the batch has ended
stop_in() { mkdir -p "$WORK/repo-lanes/$1/target/$2-scratch/drafts"; : >"$WORK/repo-lanes/$1/target/$2-scratch/drafts/${3:-STOP_QUESTIONS.md}"; }
lines() { grep -c '' "$1" 2>/dev/null || echo 0; }
sleep 1.1   # so new files are newer than the markers the relay set at its start
"$CCP" wake-scan E; sleep 4
check "T1: the relay's start sets the markers, so an old stop is no event" bash -c "[ \"$(runs)\" = 0 ] && [ ! -s '$PEND' ]"
"$CCP" wake-scan C
check "T3: no new file, no event" test ! -s "$PEND"
stop_in c q2
t="$( { TIMEFORMAT=%R; time CC_PARALLEL_LANE=C "$CCP" wake-scan C >"$WORK/scan.out" 2>&1; } 2>&1 )"
check "T2: a stop is recorded in under a second, and nothing is printed" bash -c "awk -v t='$t' 'BEGIN { exit !(t < 1) }' && [ ! -s '$WORK/scan.out' ]"
check "T2: it makes one run" runs_are 1
check "T2: whose events file has one STOP line for lane C" bash -c "[ \"$(lines "$WK/run.1")\" = 1 ] && grep -q ' C STOP .*/c/target/q2-scratch/drafts/STOP_QUESTIONS.md\$' '$WK/run.1'"
check "T2: a run is not a lane (CC_PARALLEL_LANE is unset)" grep -qx 'lane= attempt=1' "$WK/env.1"
check "T2: the run is logged in wake.log and relay.log" bash -c "grep -q 'WAKE ran rc=0 events=1 ' '$WL' && grep -q 'WAKE ran rc=0 events=1 ' '$RL'"
"$CCP" "done" --lane C Q7 >/dev/null; : >"$HOME/Downloads/REPORT_Q7.md"; "$CCP" wake-scan C
check "T4: DONE and a REPORT in one window make one run" runs_are 2
check "T4: of two lines, the DONE and the REPORT" bash -c "grep -q ' C DONE ' '$WK/run.2' && grep -q ' - REPORT .*REPORT_Q7.md\$' '$WK/run.2' && [ \"$(lines "$WK/run.2")\" = 2 ]"
stop_in d q3 PAUSED.md; "$CCP" wake-scan D; sleep 4
check "T5: PAUSED alone does not run" test "$(runs)" = 2
stop_in d q3; "$CCP" wake-scan D
check "T5: PAUSED with a STOP runs" runs_are 3
check "T5: and the run has both" bash -c "grep -q ' D PAUSED ' '$WK/run.3' && grep -q ' D STOP ' '$WK/run.3'"
echo '{}' | CC_PARALLEL_LANE=E "$CCP" hook idle; sleep 2.5
stop_in e q4; echo '{}' | CC_PARALLEL_LANE=E "$CCP" hook working; sleep 4
check "T6: a lane turning working starts no wake" test "$(runs)" = 3
echo '{}' | CC_PARALLEL_LANE=E "$CCP" hook idle
check "T6: the same lane turning idle does, through the relay" runs_are 4 80
check "T6: with its stop" grep -q ' E STOP .*q4-scratch' "$WK/run.4"
echo 4 >"$WK/sleep"; stop_in c q5; "$CCP" wake-scan C
wait_for "[ -e '$WK/running' ]" 60
: >"$HOME/Downloads/REPORT_Q5.md"; "$CCP" wake-scan C
check "T7: an event during a run waits and runs as the next batch" runs_are 6 100
check "T7: never two runs at once" test ! -e "$WK/overlap"
check "T7: the second batch holds the event that came during the first run" grep -q 'REPORT_Q5.md' "$WK/run.6"
rm -f "$WK/sleep"
stop_in d q6; "$CCP" wake-scan D; : >"$HOME/Downloads/REPORT_Q6.md"; "$CCP" wake-scan C
check "T8: two events during one batch's sleep make one run" runs_are 7
check "T8: of two lines" test "$(lines "$WK/run.7")" = 2
echo 3 >"$WK/rc"; stop_in c q7; "$CCP" wake-scan C
check "T9: a failing run is logged with its rc" wait_for "grep -q 'WAKE ran rc=3 ' '$WL'" 60
sleep 4
check "T9: with WAKE_RETRIES=0 it is not retried" test "$(runs)" = 8
check "T9: it gives up at once, and its event stays pending" bash -c "grep -q 'WAKE gave up after 1 failed runs' '$WL' && grep -q ' C STOP .*q7-scratch' '$PEND'"
rm -f "$WK/rc"
printf 'WAKE_MIN_GAP=6\n' >>"$XDG_CONFIG_HOME/cc-parallel/config"
stop_in c q8; "$CCP" wake-scan C; runs_are 9
stop_in c q9; "$CCP" wake-scan C
check "T10: WAKE_MIN_GAP defers the next batch" runs_are 10 100
# Measured on the relay's own record of each start (wake/fires, stamped just before WAKE_CMD is spawned), not on the
# stub's start.N: the stub stamps after the spawn, and a second more of start-up lag on one run (likely under the BSD
# shims, whose date is a bash wrapper) made a correct 6 s gap read as 5.
FIRES="$XDG_STATE_HOME/cc-parallel/wake/fires"
check "T10: the next run starts at least WAKE_MIN_GAP after the last" test $(( $(tail -n 1 "$FIRES" 2>/dev/null || echo 0) - $(tail -n 2 "$FIRES" 2>/dev/null | head -n 1 || echo 0) )) -ge 6
check "T10: the wait is logged" grep -q 'WAKE waits .*WAKE_MIN_GAP 6 s' "$WL"
check "T9: the next new event carries the given-up event along" bash -c "grep -q 'q7-scratch' '$WK/run.9' && grep -q 'q8-scratch' '$WK/run.9'"
printf 'WAKE_MIN_GAP=0\n' >>"$XDG_CONFIG_HOME/cc-parallel/config"
"$CCP" wake-test >"$WORK/wake-test.out" 2>&1
check "wake-test runs one batch now, with a TEST event" bash -c "grep -q 'WAKE ran rc=0 events=1' '$WORK/wake-test.out' && grep -q ' - TEST -\$' '$WK/run.11'"
cp "$XDG_CONFIG_HOME/cc-parallel/config" "$WORK/config-nowake"; printf 'WAKE_CMD=""\n' >>"$WORK/config-nowake"
check "T11: WAKE_CMD empty: wake-test says the wake is disabled" bash -c "CC_PARALLEL_CONF='$WORK/config-nowake' '$CCP' wake-test | grep -q 'wake disabled'"
stop_in c q10; CC_PARALLEL_CONF="$WORK/config-nowake" "$CCP" wake-scan C; sleep 4
check "T11: WAKE_CMD empty: no event and no run" bash -c "[ \"$(runs)\" = 11 ] && [ ! -s '$PEND' ]"
# Retries (T12-T16): a failed run gives its events back and is tried again after a backoff.
RETRY="$XDG_STATE_HOME/cc-parallel/wake/retry"
printf 'WAKE_RETRIES=2\nWAKE_RETRY_BACKOFF=2\nWAKE_RETRY_MAX_GAP=3\nWAKE_MAX_PER_HOUR=100\n' >>"$XDG_CONFIG_HOME/cc-parallel/config"
echo 7 >"$WK/rc-once"; stop_in c q11; "$CCP" wake-scan C
check "T12: a failed run is retried by the same batch" runs_are 13 100
check "T12: the retry has the failed run's event" bash -c "grep -q 'q11-scratch' '$WK/run.12' && grep -q 'q11-scratch' '$WK/run.13'"
check "T12: the failure and the backoff are logged" grep -q -E 'WAKE run failed \(rc=7\): its [0-9]+ events go back to pending; retry 1 of 2 in 2s' "$WL"
check "T12: the retry gets WAKE_ATTEMPT=2" grep -q 'attempt=2$' "$WK/env.13"
check "T12: the retry starts after the backoff" test $(( $(cat "$WK/start.13" 2>/dev/null || echo 0) - $(cat "$WK/start.12" 2>/dev/null || echo 0) )) -ge 2
check "T12: a run that then succeeds clears the retry state and the queue" bash -c "[ ! -e '$RETRY' ] && [ ! -s '$PEND' ]"
echo 9 >"$WK/rc"; stop_in d q12; "$CCP" wake-scan D
check "T13: a run that keeps failing is tried WAKE_RETRIES more times" runs_are 16 120
check "T13: then it gives up, with the events kept in pending" bash -c "grep -q 'WAKE gave up after 3 failed runs' '$WL' && grep -q ' D STOP .*q12-scratch' '$PEND' && grep -q '^gaveup 3' '$RETRY'"
check "T13: the second retry waits WAKE_RETRY_MAX_GAP, not twice the backoff" grep -q 'retry 2 of 2 in 3s' "$WL"
sleep 5
check "T13: after giving up, nothing runs on its own" test "$(runs)" = 16
"$CCP" wake-scan D; sleep 4
check "T13: a scan with no new event does not restart it" test "$(runs)" = 16
rm -f "$WK/rc"; : >"$HOME/Downloads/REPORT_Q12.md"; "$CCP" wake-scan C
check "T13: the next new event carries the kept events along" runs_are 17 60
check "T13: both are in that run, and the retry state is gone" bash -c "grep -q 'q12-scratch' '$WK/run.17' && grep -q 'REPORT_Q12.md' '$WK/run.17' && [ ! -e '$RETRY' ]"
echo 4 >"$WK/rc-once"; printf 'HOLD\n' >"$WORK/hold"; stop_in e q13; "$CCP" wake-scan E
check "T14: while the hold file says HOLD, a retry waits" wait_for "grep -q 'WAKE retry 1 waits: machine hold' '$WL'" 80
sleep 4
check "T14: and does not run" test "$(runs)" = 18
printf 'FREE\n' >"$WORK/hold"
check "T14: on FREE it runs" runs_are 19 60
check "T14: with the event" grep -q 'q13-scratch' "$WK/run.19"
printf 'WAKE_TIMEOUT=2\n' >>"$XDG_CONFIG_HOME/cc-parallel/config"; echo 6 >"$WK/sleep"
stop_in c q14; "$CCP" wake-scan C
check "T15: a run stopped by WAKE_TIMEOUT is not retried" wait_for "grep -q 'reached WAKE_TIMEOUT (2s): not retried' '$WL'" 80
sleep 8
check "T15: and its events are not put back" bash -c "[ ! -s '$PEND' ] && [ ! -e '$RETRY' ]"
rm -f "$WK/sleep" "$WK/running"; printf 'WAKE_TIMEOUT=30\n' >>"$XDG_CONFIG_HOME/cc-parallel/config"
wait_for "[ ! -d '$XDG_STATE_HOME/cc-parallel/wake/batch.d' ]" 60
r="$(runs)"; printf '%s C STOP %s\n' "$(date -u +%FT%TZ)" "$WORK/left-behind" >>"$PEND"   # as a batch lost in a reboot leaves it
kill "$(cat "$XDG_STATE_HOME/cc-parallel/relay/log/relay.pid")" 2>/dev/null; sleep 1; "$CCP" up >/dev/null
check "T16: the relay's start runs events a lost batch left pending" runs_are $((r + 1)) 80
check "T16: with that event" grep -q 'left-behind' "$WK/run.$((r + 1))"

CC_PARALLEL_NO_ATTACH=1 "$CCP" wall >/dev/null 2>&1
check "the wall tiles all six lanes" test "$(tmux -L parallel-wall-A_B_C_D_E_F list-panes -t wall:lanes | wc -l)" -eq 6
check "the wall refuses more lanes than fit" bash -c "WALL_MAX=4 CC_PARALLEL_NO_ATTACH=1 '$CCP' wall 2>&1 | grep -q 'too many'"
CC_PARALLEL_NO_ATTACH=1 "$CCP" wall A C >/dev/null 2>&1
check "a wall of a subset shows only those lanes" test "$(tmux -L parallel-wall-A_C list-panes -t wall:lanes | wc -l)" -eq 2

# gc: old caches go; the current task's, a fresh one, the lane's own target/ and anything outside the globs stay.
LB="$WORK/repo-lanes/b"; LC="$WORK/repo-lanes/c"
mkdir -p "$LB/target/q1-scratch/clone/target/debug" "$LB/target/q2-scratch/clone/target/debug" "$LC/target/q3-scratch/clone/target/debug" "$LB/target/debug" "$LB/keepme/clone/target"
touch -t "$(ago 10800)" "$LB/target/q1-scratch/clone/target/debug" "$LB/target/q1-scratch/clone/target" "$LB/target/q2-scratch/clone/target/debug" "$LB/target/q2-scratch/clone/target"
echo 'Q2' >"$XDG_STATE_HOME/cc-parallel/status/B.code"
printf 'GC_GLOBS="target/*-scratch/clone/target target"\n' >>"$XDG_CONFIG_HOME/cc-parallel/config"
mkdir -p "$LB/target/q21-scratch/clone/target/debug"; touch -t "$(ago 10800)" "$LB/target/q21-scratch/clone/target/debug" "$LB/target/q21-scratch/clone/target"
"$CCP" gc --dry-run >"$WORK/gc-dry.out" 2>&1  # to a file: grep -q on a pipe closes it early and cc-parallel's next echo hits a broken pipe
check "gc --dry-run lists without removing" bash -c "grep -q 'would remove .*q1-scratch' '$WORK/gc-dry.out' && [ -d '$LB/target/q1-scratch/clone/target' ]"
check "gc does not keep q21's cache for the current task Q2 (the code matches a whole name, not a substring)" grep -q 'would remove .*q21-scratch' "$WORK/gc-dry.out"
"$CCP" gc >/dev/null
check "gc removes an old cache of a finished task" test ! -e "$LB/target/q1-scratch/clone/target"
check "gc keeps the lane's current task's cache" test -d "$LB/target/q2-scratch/clone/target"
check "gc keeps a cache used in the last hour" test -d "$LC/target/q3-scratch/clone/target"
check "gc never removes a lane's own target/" test -d "$LB/target/debug"
check "gc touches nothing outside its globs" test -d "$LB/keepme/clone/target"

# The status line: lane chip · state · model · sprint · time on it, coloured by state; STOP when a lane's stop file is newer than its last launch or relay.
SD="$XDG_STATE_HOME/cc-parallel/status"
printf 'Opus · Q2 Two\n' >"$SD/B.label"; printf 'working 0 hook\n' >"$SD/B"
[ -e "$SD/B.done" ] && { check "bar: a lane that ran done is blue, with done" bash -c "'$CCP' bar B | grep -q 'bg=colour75.* done'"; mv "$SD/B.done" "$SD/B.done.used"; }
check "bar: a working lane is green and shows lane, state, label and time" bash -c "LANG=C.UTF-8 '$CCP' bar B | grep -q '^#\[bg=colour75,fg=colour16,bold\] PARALLEL v[0-9.]* #\[bg=colour236,fg=colour252,nobold\] #\[bg=colour71,fg=colour16,bold\] B #\[bg=colour236,fg=colour71\] ● working#\[fg=colour252,nobold\] · Opus · Q2 Two #\[fg=colour245\]0h0[0-9]m #\[default\]\$'"
check "bar: without UTF-8 the marks are plain ASCII" bash -c "LANG=C LC_ALL=C '$CCP' bar B | grep -q '\] \* working#.*\] | Opus'"
printf 'waiting 0 hook\n' >"$SD/B"
check "bar: a waiting lane is amber" bash -c "'$CCP' bar B | grep -q 'bg=colour214.* waiting'"
mkdir -p "$LB/target/q2-scratch/drafts"; touch -t "$(ago -60)" "$LB/target/q2-scratch/drafts/STOP_QUESTIONS.md"
check "bar: a stop file newer than the launch makes the lane red, with STOP" bash -c "'$CCP' bar B | grep -q 'bg=colour203.* STOP#'"
touch -t "$(ago 86400)" "$LB/target/q2-scratch/drafts/STOP_QUESTIONS.md"
check "bar: an older stop file does not" bash -c "! '$CCP' bar B | grep -q STOP"
"$CCP" statusbar >/dev/null 2>&1
check "statusbar: the lanes' status line runs cc-parallel bar" bash -c "tmux show -t parallel -v status-left | grep -q 'bar #{window_name}'"
check "statusbar: the window list is hidden" test -z "$(tmux show -w -t parallel:B -v window-status-format 2>/dev/null)"
check "statusbar: an open wall's status line sums up its own lanes" bash -c "tmux -L parallel-wall-A_C show -gv status-left | grep -q 'bar --wall A C)'"
check "statusbar: each wall pane's title is its lane's bar" bash -c "tmux -L parallel-wall-A_C show -gv pane-border-format | grep -q 'bar --border #{pane_title}'"
check "statusbar: a lane in a wall has no status line of its own" test "$(tmux show -t parallel-view-A -v status)" = off
check "bar --wall: one chip per lane, then the count in each state" bash -c "'$CCP' bar --wall A B | grep -q '\] A #.*\] B #.*2 lanes'"
RV="$XDG_STATE_HOME/cc-parallel/relay/log/relay.version"
check "the relay writes the version it runs" test "$(cat "$RV")" = "$("$CCP" version | cut -d' ' -f2)"
check "bar: the bottom-left corner shows PARALLEL and the relay's version" bash -c "'$CCP' bar B | grep -q '^#\[bg=colour75[^]]*\] PARALLEL v$(cat "$RV") #'"
check "bar --wall: so does a wall's" bash -c "'$CCP' bar --wall A B | grep -q '^#\[bg=colour75[^]]*\] PARALLEL v$(cat "$RV") #'"
check "bar: the relay window shows it too" bash -c "'$CCP' bar relay | grep -q 'PARALLEL v$(cat "$RV") #.*relay'"
cp "$RV" "$RV.real"; echo 0.0.1 >"$RV"
check "bar: a relay on an older version shows it in red, with what is installed" bash -c "'$CCP' bar B | grep -q '^#\[bg=colour203[^]]*\] PARALLEL v0.0.1 #.*installed v$(cat "$RV.real"): restart relay'"
mv "$RV.real" "$RV"
check "bar --border: a wall pane's title has no version badge" bash -c "! '$CCP' bar --border B | grep -q PARALLEL"
# The clock on a lane: running while it is on its task, stopped when the task is done or the session has ended.
SD="$XDG_STATE_HOME/cc-parallel/status"; mkdir -p "$SD/keep-F"; for f in F F.code F.done; do [ -e "$SD/$f" ] && mv "$SD/$f" "$SD/keep-F/"; done
echo T9 >"$SD/F.code"; touch -t "$(ago 7200)" "$SD/F.code"
echo working >"$SD/F"; touch -t "$(ago 3600)" "$SD/F"
check "bar: a working lane's clock runs from its launch" bash -c "'$CCP' bar F | grep -q '\]2h00m '"
echo ended >"$SD/F"; touch -t "$(ago 3600)" "$SD/F"
check "bar: an ended lane's clock stops when its session ended" bash -c "'$CCP' bar F | grep -q '\]1h00m '"
echo idle >"$SD/F"; touch "$SD/F"; : >"$SD/F.done"; touch -t "$(ago 1800)" "$SD/F.done"
check "bar: a done lane's clock stops when it ran cc-parallel done" bash -c "'$CCP' bar F | grep -q '\]1h30m '"
rm -f "$SD/F" "$SD/F.code" "$SD/F.done"; mv "$SD/keep-F/"* "$SD/" 2>/dev/null; rmdir "$SD/keep-F"

# macOS's tmux names a pane by its executable, and Claude Code's native installer runs a binary named by its version.
mkdir -p "$WORK/stub2"; cp "$(command -v bash)" "$WORK/stub2/2.1.31"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$WORK/stub2/2.1.31" "$WORK/stub/claude.sh" >"$WORK/bin/claude-v"; chmod +x "$WORK/bin/claude-v"
tmux send-keys -t parallel:D "CC_PARALLEL_LANE=D '$WORK/bin/claude-v'" Enter
wait_for "[ \"\$(tmux display-message -p -t parallel:D '#{pane_current_command}')\" = 2.1.31 ]"
"$CCP" send D r1.md >/dev/null
check "a pane named by Claude Code's version counts as Claude Code" wait_for "grep -q 'Read $HOME/Downloads/r1.md whole' '$HOME/claude-input-D' 2>/dev/null"

# Paths: through a symlink, and with a space (the hooks' command must still be valid JSON for --settings).
ln -s "$CCP" "$WORK/bin/ccp-link"
check "a symlinked cc-parallel finds its real path" bash -c "'$WORK/bin/ccp-link' launch E t1.md opus task </dev/null >/dev/null 2>&1; grep -q '$CCP done T1' '$HOME/claude-args-E'"
mkdir -p "$WORK/with space/bin"; cp "$CCP" "$WORK/with space/bin/cc-parallel"
"$WORK/with space/bin/cc-parallel" launch F t1.md opus task </dev/null >/dev/null 2>&1
if command -v python3 >/dev/null 2>&1; then
  check "a path with a space gives valid --settings JSON" python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["hooks"]["Stop"][0]["hooks"][0]["command"].startswith(sys.argv[2])' "$(sed -n 4p "$HOME/claude-args-F")" "$WORK/with\\ space/bin/cc-parallel hook"
else
  check "a path with a space gives valid --settings JSON" grep -qF 'with\\ space/bin/cc-parallel hook idle' "$HOME/claude-args-F"
fi

# Remote Control: a lane reaches a supervisor on another device (claude.ai, the phone app, a cloud session or another
# machine) only when the lane's own session is connected to Remote Control, so REMOTE_CONTROL=on asks each launch for it.
check "by default a launch does not connect to Remote Control" bash -c "! grep -q -- '--remote-control' '$HOME/claude-args-E'"
printf 'REMOTE_CONTROL=on\n' >>"$XDG_CONFIG_HOME/cc-parallel/config"
RC_CLEAN=(env -u CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC -u CLAUDE_CODE_DISABLE_FEATURE_FLAGS -u CLAUDE_CODE_USE_BEDROCK -u CLAUDE_CODE_USE_VERTEX -u CLAUDE_CODE_USE_FOUNDRY -u ANTHROPIC_BASE_URL -u ANTHROPIC_API_KEY)
"${RC_CLEAN[@]}" "$CCP" launch E t1.md opus task </dev/null >"$WORK/rc.out" 2>&1
check "REMOTE_CONTROL=on connects the lane's session to Remote Control" grep -qx -- '--remote-control' "$HOME/claude-args-E"
check "the Remote Control session is named after the tmux session and the lane" bash -c "grep -A1 -x -- '--remote-control' '$HOME/claude-args-E' | tail -n1 | grep -qx parallel-E"
check "the hooks stay in --settings beside Remote Control" grep -q '"Stop"' "$HOME/claude-args-E"
check "with nothing blocking it, the launch gives no Remote Control warning" bash -c "! grep -q 'warning' '$WORK/rc.out'"
"${RC_CLEAN[@]}" CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 "$CCP" launch E t1.md opus task </dev/null >"$WORK/rc.out" 2>&1
check "a launch warns when the environment keeps Remote Control off" grep -q 'Remote Control.*CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC' "$WORK/rc.out"
printf 'CLAUDE_FLAGS="--rc"\n' >>"$XDG_CONFIG_HOME/cc-parallel/config"
"$CCP" launch E t1.md opus task </dev/null >/dev/null 2>&1
check "a launch whose CLAUDE_FLAGS already ask for Remote Control does not ask twice" bash -c "[ \"\$(grep -cxE -- '--remote-control|--rc' '$HOME/claude-args-E')\" -eq 1 ]"
sed_i '/^REMOTE_CONTROL=on$/d; /^CLAUDE_FLAGS="--rc"$/d' "$XDG_CONFIG_HOME/cc-parallel/config"

# Restore: when up recreates a lost lane window, it resumes that lane's last session (claude --resume <id>) with its
# model and hooks; a lane with nothing to resume, one that ran done, or one exited with /exit comes back at a shell.
SD="$XDG_STATE_HOME/cc-parallel/status"
hook_json() { printf '{"session_id":"%s","transcript_path":"%s","cwd":"/x","hook_event_name":"Stop"%s}' "$2" "$3" "${4:+,\"reason\":\"$4\"}" | CC_PARALLEL_LANE="$1" CC_PARALLEL_STATUS="$SD" "$CCP" hook "${5:-idle}"; }
mkdir -p "$WORK/transcripts"; for l in B D E F; do : >"$WORK/transcripts/s-$l.jsonl"; done
rm -f "$SD/B.done" "$SD/C.done" "$SD/F.model"; printf 'opus\n' >"$SD/B.model"; printf 'Sonnet · T1 first task\n' >"$SD/F.label"
for l in B C D E F; do hook_json "$l" "sess-$l" "$WORK/transcripts/s-$l.jsonl"; done
check "the hooks record each lane's session id and transcript" bash -c "[ \"\$(cat '$SD/B.session')\" = \"sess-B
$WORK/transcripts/s-B.jsonl\" ]"
hook_json D sess-D "$WORK/transcripts/s-D.jsonl" prompt_input_exit ended
check "a session ended with /exit is marked as exited" test -e "$SD/D.exited"
check "restore refuses a lane whose session left no transcript" bash -c "'$CCP' restore C 2>&1 | grep -q 'lane C has nothing to resume: session sess-C has no transcript on disk'"
rm -f "$HOME"/claude-args-[BCDEF]
tmux kill-window -t parallel:E
"$CCP" up --no-restore >/dev/null
sleep 1
check "up --no-restore brings a lost lane back at a shell" bash -c "[ ! -e '$HOME/claude-args-E' ] && [ \"\$(tmux display-message -p -t parallel:E '#{pane_current_command}')\" = bash ]"
for l in B C D F; do tmux kill-window -t "parallel:$l"; done
"$CCP" up >"$WORK/up-restore.out" 2>&1
check "up resumes lane B's session by its id" wait_for "grep -qx -- '--resume' '$HOME/claude-args-B' 2>/dev/null && grep -qx sess-B '$HOME/claude-args-B'"
check "the resumed session keeps its launch model" bash -c "grep -A1 -x -- '--model' '$HOME/claude-args-B' | grep -qx opus"
check "the resumed session keeps the status hooks" grep -q '"Stop"' "$HOME/claude-args-B"
check "the resumed session gets no prompt: it waits as it was" bash -c "! grep -q 'lane B' '$HOME/claude-args-B'"
check "a lane launched before 0.2.12 resumes with the model its status line names" wait_for "grep -A1 -x -- '--model' '$HOME/claude-args-F' 2>/dev/null | grep -qx sonnet"
check "the restored lane's state says so" grep -q '^starting [0-9]* restore sess-B' "$SD/B"
check "the resumed session gets a SessionStart hook" grep -q '"SessionStart".*hook started' "$HOME/claude-args-B"
cp "$SD/B" "$WORK/B.state-before"
check "SessionStart on a resumed session says resumed, not starting for good" bash -c "printf '{\"session_id\":\"sess-B\",\"hook_event_name\":\"SessionStart\",\"source\":\"resume\"}' | CC_PARALLEL_LANE=B CC_PARALLEL_STATUS='$SD' '$CCP' hook started && grep -q '^resumed [0-9]* hook' '$SD/B'"
check "status shows the resumed lane as resumed" bash -c "'$CCP' status | grep -Eq '^B +resumed '"
printf 'starting %s restore sess-B\n' "$(( $(date +%s) - 300 ))" >"$SD/B"
check "a lane resumed before the SessionStart hook shows resumed after two minutes" bash -c "'$CCP' status | grep -Eq '^B +resumed '"
cp "$WORK/B.state-before" "$SD/B"
cp -p "$SD/E" "$WORK/E.state-before" 2>/dev/null || : >"$WORK/E.state-before"
printf 'starting %s launch T9 task\n' "$(date +%s)" >"$SD/E"
check "SessionStart on a fresh launch leaves starting for its first prompt" bash -c "echo '{}' | CC_PARALLEL_LANE=E CC_PARALLEL_STATUS='$SD' '$CCP' hook started && grep -q '^starting [0-9]* launch T9' '$SD/E'"
if [ -s "$WORK/E.state-before" ]; then cp -p "$WORK/E.state-before" "$SD/E"; else rm -f "$SD/E"; fi
check "up says which lanes it resumed and why others are at a shell" bash -c "grep -q 'created window B, resuming its session sess-B' '$WORK/up-restore.out' && grep -q 'created window C (at a shell: session sess-C has no transcript on disk)' '$WORK/up-restore.out' && grep -q 'created window D (at a shell: its session was exited)' '$WORK/up-restore.out'"
check "lanes with no transcript, or exited with /exit, are left at a shell" bash -c "[ ! -e '$HOME/claude-args-C' ] && [ ! -e '$HOME/claude-args-D' ]"
wait_for "[ \"\$(tmux display-message -p -t parallel:B '#{pane_current_command}')\" = claude ]"
tmux send-keys -t parallel:B /exit Enter
check "when a resumed session ends, its window keeps a shell for the relay" wait_for "[ \"\$(tmux display-message -p -t parallel:B '#{pane_current_command}')\" = bash ]"
"$CCP" "done" --lane F T1 >/dev/null
check "a lane that ran done is not resumed" bash -c "'$CCP' restore F 2>&1 | grep -q 'ran cc-parallel done'"
check "a later hook in the lane clears the exited mark" bash -c "CC_PARALLEL_LANE=D CC_PARALLEL_STATUS='$SD' '$CCP' hook working </dev/null; [ ! -e '$SD/D.exited' ]"
printf 'HOLD\n' >"$WORK/hold"; tmux kill-window -t parallel:E; rm -f "$HOME/claude-args-E"
"$CCP" up >"$WORK/up-held.out" 2>&1
check "under a machine hold up resumes nothing, and says how to resume later" bash -c "grep -q 'created window E (at a shell: machine hold .* cc-parallel restore E once FREE)' '$WORK/up-held.out' && sleep 1 && [ ! -e '$HOME/claude-args-E' ]"
check "under a machine hold restore refuses" bash -c "'$CCP' restore E 2>&1 | grep -q 'not resuming lane E until it says FREE'"
printf 'FREE\n' >"$WORK/hold"
"$CCP" launch E t1.md opus task </dev/null >/dev/null 2>&1
check "a fresh launch forgets the lane's previous session" test ! -e "$SD/E.session"

# Systems: a native Windows shell is pointed to WSL2; WSL and macOS each get their own launcher.
fake_uname() { mkdir -p "$WORK/uname-$1"; printf '#!/bin/sh\ncase "$1" in -r) echo "%s" ;; *) echo "%s" ;; esac\n' "$3" "$2" >"$WORK/uname-$1/uname"; chmod +x "$WORK/uname-$1/uname"; }
fake_uname win MINGW64_NT-10.0-19045 3.4.10; fake_uname wsl Linux 5.15.167.4-microsoft-standard-WSL2; fake_uname mac Darwin 24.1.0
check "on a native Windows shell, cc-parallel points to WSL2" bash -c "! PATH='$WORK/uname-win:$PATH' '$CCP' status >/dev/null 2>'$WORK/win.err' && grep -q 'inside WSL2' '$WORK/win.err'"
check "on WSL, install-app gives a Windows Terminal command line" bash -c "PATH='$WORK/uname-wsl:$PATH' '$CCP' install-app | grep -q 'wsl.exe -d'"
check "on macOS, install-app makes a double-clickable .command" bash -c "PATH='$WORK/uname-mac:$PATH' '$CCP' install-app >/dev/null && [ -x '$HOME/Applications/Parallel Wall.command' ] && grep -q ' wall\$' '$HOME/Applications/Parallel Wall.command'"

# The inbox: two queues in the same second must not overwrite each other, and a chain runs in the order it was queued.
IN="$XDG_STATE_HOME/cc-parallel/relay/inbox"; SENT="$XDG_STATE_HOME/cc-parallel/relay/sent"
printf '# T6 · chained first\n' >"$HOME/Downloads/t6.md"; printf '# T7 · chained second\n' >"$HOME/Downloads/t7.md"
"$CCP" queue C t6.md opus task --after-done >/dev/null; "$CCP" queue C t7.md opus task --after-done >/dev/null
check "two queues back to back both reach the inbox" test "$(ls "$IN"/C-*-launch.txt 2>/dev/null | wc -l)" -eq 2
check "an inbox name carries a two-digit number within its second" bash -c "ls '$IN' | grep -Eq '^C-[0-9]{8}T[0-9]{6}-[0-9]{2}-launch\.txt\$'"
"$CCP" "done" --lane C T0 >/dev/null   # lane C's earlier task is done
check "the first of a chain launches after done" wait_for "grep -q 'T6 · lane C' '$HOME/claude-args-C' 2>/dev/null" 80
sleep 3
check "the second waits for the first to run done" grep -q 'T6 · lane C' "$HOME/claude-args-C"
CC_PARALLEL_LANE=C CC_PARALLEL_STATUS="$XDG_STATE_HOME/cc-parallel/status" "$CCP" "done" T6 >/dev/null
check "the second of a chain launches after the first runs done" wait_for "grep -q 'T7 · lane C' '$HOME/claude-args-C' 2>/dev/null" 80
wait_for "[ \"\$(tmux display-message -p -t parallel:C '#{pane_current_command}')\" = claude ]"
R1="$(sha256 "$HOME/Downloads/r1.md" | cut -c1-8)"
printf 'r1.md %s\n' "$R1" >"$IN/C-20260101T000003-relay.txt"
check "a hand-written inbox name without the number is still delivered" wait_for "[ -f '$SENT/C-20260101T000003-relay.txt' ]"
: >"$SENT/C-20260101T000004-relay.txt"   # a name already taken in sent/
printf 'r1.md %s\n' "$R1" >"$IN/C-20260101T000004-relay.txt"
check "a file whose name is taken in sent/ still leaves the inbox" wait_for "[ ! -e '$IN/C-20260101T000004-relay.txt' ] && ls '$SENT'/C-20260101T000004-relay.txt.* >/dev/null 2>&1"
sleep 3
check "and it is typed once, not on every poll" test "$(grep -c 'SENT C-20260101T000004-relay.txt' "$XDG_STATE_HOME/cc-parallel/relay/log/relay.log")" -eq 1
# A later launch never jumps an earlier one for the same lane: here the earlier one waits for lane C to be free, and
# the later --exit one must not end lane C's session meanwhile.
T6S="$(sha256 "$HOME/Downloads/t6.md" | cut -c1-8)"; nx="$(grep -cx /exit "$HOME/claude-input-C")"
printf 't6.md opus task %s\n' "$T6S" >"$IN/.o0" && mv "$IN/.o0" "$IN/C-20260101T000005-00-launch.txt"
printf 't6.md opus task %s exit\n' "$T6S" >"$IN/.o1" && mv "$IN/.o1" "$IN/C-20260101T000005-01-launch.txt"
check "a launch waits while an earlier one for its lane is in the inbox" wait_for "grep -q 'HOLD C-20260101T000005-01-launch.txt: waits for C-20260101T000005-00-launch.txt' '$XDG_STATE_HOME/cc-parallel/relay/log/relay.log'"
sleep 2
check "and sends no /exit meanwhile" test "$(grep -cx /exit "$HOME/claude-input-C")" -eq "$nx"
rm -f "$IN/C-20260101T000005-01-launch.txt" "$IN/C-20260101T000005-00-launch.txt"

# status and doctor: read-only views of everything above.
"$CCP" status >"$WORK/status.out" 2>&1
check "status: the relay, its version and its last poll" grep -q "^relay:  running, pid [0-9]*, version $("$CCP" version | cut -d' ' -f2), last poll [0-9]*s ago\$" "$WORK/status.out"
check "status: recent rejects, with why" grep -q 'REJECT .*changed after it was queued' "$WORK/status.out"
check "status: the wake and its last run" bash -c "grep -q '^wake:   on, [0-9]* event(s) queued' '$WORK/status.out' && grep -q '  last run: .*WAKE ran rc=' '$WORK/status.out'"
check "status: a lane's task from its status line" grep -q '^A .*Opus 5.5 · T7' "$WORK/status.out"
mkdir -p "$HOME/.ssh"; "$CCP" doctor >"$WORK/doctor.out" 2>&1; drc=$?
check "doctor passes on a healthy setup" bash -c "[ $drc = 0 ] && grep -q '^doctor: [0-9]* ok, [0-9]* warning(s), 0 failure(s)' '$WORK/doctor.out'"
check "doctor finds the lanes' hooks in their Claude Code processes" grep -q "^ok    [0-9]* lane(s) run Claude Code with cc-parallel's hooks" "$WORK/doctor.out"
check "doctor finds the secret file rules in those lanes" bash -c "! grep -q '^warn  running without some of the secret file rules' '$WORK/doctor.out'"
echo "a made-up key" >"$HOME/.ssh/newer_key"; "$CCP" doctor >"$WORK/doctor-key.out" 2>&1; rm -f "$HOME/.ssh/newer_key"
check "doctor names lanes started before a rule" grep -q '^warn  running without some of the secret file rules (started before them): .*next launch' "$WORK/doctor-key.out"
check "doctor checks the relay's version" grep -q '^ok    the relay runs this version' "$WORK/doctor.out"
cp "$XDG_CONFIG_HOME/cc-parallel/config" "$WORK/config-doc"
printf 'WAKE_CMD=%q
STATE_DIR=%q
' "NTFY_TOKEN=s3cret-tok $WORK/wake-stub --x" "$WORK/doc-state" >>"$WORK/config-doc"
DS="$WORK/doc-state/relay"; mkdir -p "$DS/inbox" "$DS/sent" "$DS/rejected" "$DS/log" "$WORK/doc-state/status"
echo 999999 >"$DS/log/relay.pid"                           # a relay that died
: >"$DS/inbox/.new-A-1-2"; touch -t "$(ago 600)" "$DS/inbox/.new-A-1-2"   # a send interrupted half way
: >"$DS/inbox/.armed-B-20260101T000000-00-launch.txt"      # a marker without its launch
printf 'x.md opus task 12345678\n' >"$DS/inbox/C-20260101T000000-00-launch.txt"; touch -t "$(ago 7200)" "$DS/inbox/C-20260101T000000-00-launch.txt"
printf '%s HOLD C-20260101T000000-00-launch.txt: lane C is at %s\n' "$(date -u +%FT%TZ)" "'vim'" >"$DS/log/relay.log"
CC_PARALLEL_CONF="$WORK/config-doc" "$CCP" doctor >"$WORK/doctor-bad.out" 2>&1; drc=$?
check "doctor fails, exit 1, when the relay died" bash -c "[ $drc = 1 ] && grep -q '^FAIL  relay.pid names pid 999999, which is not running' '$WORK/doctor-bad.out'"
check "doctor spots a half-made inbox file and a stale marker" bash -c "grep -q '^warn  inbox: .new-A-1-2 was left half made' '$WORK/doctor-bad.out' && grep -q '^warn  inbox: marker .armed-B-.* has no launch file left' '$WORK/doctor-bad.out'"
check "doctor names a launch waiting over an hour, and why" grep -q "^warn  inbox: C-20260101T000000-00-launch.txt has waited 2h: lane C is at 'vim'" "$WORK/doctor-bad.out"
check "doctor names WAKE_CMD's command but never prints its words" bash -c "grep -q '^ok    WAKE_CMD runs wake-stub' '$WORK/doctor-bad.out' && ! grep -q 's3cret' '$WORK/doctor-bad.out'"
CC_PARALLEL_CONF="$WORK/config-doc" "$CCP" status >"$WORK/status-bad.out" 2>&1
check "status names a held launch and the relay's reason" bash -c "grep -A1 '^  C-20260101T000000-00-launch.txt  x.md opus task 12345678' '$WORK/status-bad.out' | grep -q \"held for [0-9]*s: lane C is at 'vim'\""
check "status and doctor changed nothing in the state they read" bash -c "[ -e '$DS/inbox/.new-A-1-2' ] && [ -e '$DS/inbox/.armed-B-20260101T000000-00-launch.txt' ] && [ -z \"\$(find '$DS/sent' '$DS/rejected' -mindepth 1)\" ] && [ \"\$(cat '$DS/log/relay.pid')\" = 999999 ]"
# Sprint metrics: launch closes each task with a line in sprints.log; status sums them and the current one.
SL="$XDG_STATE_HOME/cc-parallel/status/sprints.log"
check "metrics: a launch closes the lane's last task in sprints.log" grep -q ' A T1 opus task left ' "$SL"
check "metrics: a task that ran done is closed as done" grep -q ' A T2 sonnet task done ' "$SL"
check "metrics: status counts each lane's sprints" grep -Eq '^  A +[0-9]+ +[1-9][0-9]* ' "$WORK/status.out"
MS="$WORK/met-state"; mkdir -p "$MS/status"; MT="$WORK/met-transcript.jsonl"
n0=$(( $(date +%s) - 5400 ))
{ printf '{"type":"user","message":{"role":"user","content":"say \\"usage\\":{\\"input_tokens\\":999999}"}}\n'
  printf '{"message":{"id":"msg_01a","role":"assistant","content":[],"usage":{"input_tokens":10,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000,"output_tokens":1}},"type":"assistant"}\n'
  printf '{"message":{"id":"msg_01a","role":"assistant","content":[],"usage":{"input_tokens":10,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000,"cache_creation":{"ephemeral_5m_input_tokens":100},"output_tokens":400}},"type":"assistant"}\n'
  printf '{"message":{"id":"msg_01b","role":"assistant","content":[],"usage":{"input_tokens":5,"cache_creation_input_tokens":0,"cache_read_input_tokens":2000,"output_tokens":600}},"type":"assistant"}\n'; } >"$MT"
printf '%s M1 opus task\n' "$n0" >"$MS/status/A.sprint"; printf 'sid1 %s\nsid2 %s\n' "$MT" "$WORK/no-such.jsonl" >"$MS/status/A.sessions"
now_e=$(date +%s)
{ printf '%s A Q1 opus task done %s 1000 2000 30000 4000\n' $(( now_e - 86400 )) $(( now_e - 86400 - 7200 ))
  printf '%s A Q2 opus task done %s 3000 4000 50000 6000\n' $(( now_e - 3600 )) $(( now_e - 3600 - 3600 ))
  printf '%s A Q3 sonnet task stop %s 1 1 1 1\n' $(( now_e - 600 )) $(( now_e - 1200 ))
  printf '%s A Q0 opus task done %s 1 1 1 1\n' $(( now_e - 40 * 86400 )) $(( now_e - 41 * 86400 )); } >"$MS/status/sprints.log"
cp "$XDG_CONFIG_HOME/cc-parallel/config" "$XDG_CONFIG_HOME/cc-parallel/config-met"; printf 'STATE_DIR=%q\nCLAUDE_BIN=true\n' "$WORK/met-state" >>"$XDG_CONFIG_HOME/cc-parallel/config-met"
CC_PARALLEL_CONF="$XDG_CONFIG_HOME/cc-parallel/config-met" "$CCP" status >"$WORK/status-met.out" 2>&1
check "metrics: sprints of the last 30 days by outcome, with the average done time and tokens" grep -Eq '^  A +3 +2 +1 +0  1h30m +5k/40k/5k ' "$WORK/status-met.out"
check "metrics: the running task's tokens, each message once, from every session" grep -Eq '^  A .* M1 opus running 1h30m 115/3k/1k$' "$WORK/status-met.out"
check "metrics: by model, how many landed" grep -q 'opus: 2 ran, 2 done (100%), 1h30m and 5k output tokens per done' "$WORK/status-met.out"
check "metrics: status wrote nothing" bash -c "[ -f '$MS/status/A.sprint' ] && [ \"\$(wc -l <'$MS/status/sprints.log')\" -eq 4 ]"
CC_PARALLEL_CONF="$XDG_CONFIG_HOME/cc-parallel/config-met" "$CCP" launch A t1.md opus task >/dev/null 2>&1
check "metrics: launch closes the open task with its tokens" grep -Eq " A M1 opus task left $n0 15 100 3000 1000 -\$" "$MS/status/sprints.log"
check "metrics: and opens the new one" grep -q ' T1 opus task -$' "$MS/status/A.sprint"
printf '{"session_id":"s-9","transcript_path":"/tmp/s9.jsonl"}' | CC_PARALLEL_LANE=A CC_PARALLEL_STATUS="$MS/status" "$CCP" hook working
printf '{"session_id":"s-9","transcript_path":"/tmp/s9.jsonl"}' | CC_PARALLEL_LANE=A CC_PARALLEL_STATUS="$MS/status" "$CCP" hook idle
check "metrics: the hooks list each session of the task once" test "$(grep -c '^s-9 /tmp/s9.jsonl$' "$MS/status/A.sessions")" -eq 1
# A sanitized transcript in Claude Code's own format (2.1: usage before content, one line per content block, a tool
# call whose raw JSON input holds "usage", "id" and "type", a synthetic error, a cost-state line), its subagent's
# transcript beside it, and a resumed session that copies one message. Expected: each API message once, at its largest.
FX="$WORK/fx"; cp -R "$ROOT/tests/fixtures/transcript" "$FX"; FX1="$FX/0b9c7f1e-1111-4a2b-9c3d-000000000001.jsonl"; FX2="$FX/0b9c7f1e-2222-4a2b-9c3d-000000000002.jsonl"
FS="$WORK/fx-state"; mkdir -p "$FS/status"; printf '%s F1 opus task\n' "$n0" >"$FS/status/A.sprint"; printf 's1 %s\ns2 %s\n' "$FX1" "$FX2" >"$FS/status/A.sessions"
sed "s|^STATE_DIR=.*|STATE_DIR=$FS|" "$XDG_CONFIG_HOME/cc-parallel/config-met" >"$XDG_CONFIG_HOME/cc-parallel/config-fx"
CC_PARALLEL_CONF="$XDG_CONFIG_HOME/cc-parallel/config-fx" "$CCP" status >"$WORK/status-fx.out" 2>&1
check "metrics: a real-format transcript counts only its messages' own usage, with its subagents" grep -Eq '^  A .* F1 opus running 1h30m 4k/48k/597$' "$WORK/status-fx.out"
CC_PARALLEL_CONF="$XDG_CONFIG_HOME/cc-parallel/config-fx" "$CCP" launch A t1.md opus task >/dev/null 2>&1
check "metrics: a real-format transcript closes with exact counts" grep -Eq " A F1 opus task left $n0 12 3900 47800 597 - - claude-opus-5-5\$" "$FS/status/sprints.log"
rm -rf -- "$FX/0b9c7f1e-1111-4a2b-9c3d-000000000001"; printf '%s F2 opus task\n' "$n0" >"$FS/status/A.sprint" && printf 's1 %s\n' "$FX1" >"$FS/status/A.sessions"
CC_PARALLEL_CONF="$XDG_CONFIG_HOME/cc-parallel/config-fx" "$CCP" launch A t1.md opus task >/dev/null 2>&1
check "metrics: a transcript without subagents counts its own messages" grep -Eq " A F2 opus task left $n0 4 1600 31200 407 - - claude-opus-5-5\$" "$FS/status/sprints.log"
MI="$WORK/mi.jsonl"
{ printf '{"message":{"model":"<synthetic>","id":"m0","role":"assistant"},"type":"assistant"}\n{"message":{"model":"<synthetic>","id":"m1","role":"assistant"},"type":"assistant"}\n'
  printf '{"message":{"model":"claude-opus-5-6","id":"m2","role":"assistant","content":[{"type":"tool_use","input":{"model":"haiku","message":{"id":"x"}}}]},"type":"assistant"}\n'; } >"$MI"
check "metrics: the model id is the answers' own, not a tool call's or a synthetic one" test "$("$CCP" model-ids "$MI" "$WORK/none.jsonl")" = claude-opus-5-6
# A task's code: the first word of its title, or the word after "Sprint", "Task", "Grounding" or "Ground" when it has a digit.
tcode() { printf '%s\n' "$1" >"$HOME/Downloads/tc.md"; CC_PARALLEL_CONF="$XDG_CONFIG_HOME/cc-parallel/config-met" "$CCP" launch A tc.md opus task 2>/dev/null | sed -n 's/^lane A · .* · \([^ ]*\) · opus .*/\1/p'; }
check "codes: T101 and Q9:" test "$(tcode '# T101 · fix') $(tcode '# Q9: x')" = "T101 Q9"
check "codes: a sprint, grounding or task is coded by the word after, when that has a digit" test "$(tcode '# Sprint Q1129 ROSTER') $(tcode '# Grounding: A6-2b why') $(tcode '# SPRINT AR-1a: roles') $(tcode '# Ground Q9')" = "Q1129 A6-2b AR-1a Q9"
check "codes: a bare number keeps its kind" test "$(tcode '# Task 3. fix') $(tcode '# Sprint 12: x')" = "Task-3 Sprint-12"
check "codes: with no digit after it, the first word stays" test "$(tcode '# Sprint: lane C changed 3 files') $(tcode '# Task (lane H): x') $(tcode '# GROUNDING — SNP S1')" = "Sprint Task GROUNDING"
# Lessons (LESSONS=on): a lane records one, it waits for review, an approved one goes into the kickoffs it matches
# (most specific first, within LESSONS_MAX), and each closed task scores the lessons it was given.
LC="$XDG_CONFIG_HOME/cc-parallel/config-lessons"; LSD="$WORK/les-state"; mkdir -p "$LSD/status"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" >"$HOME/les-args"\n' >"$WORK/bin/claude-les"; chmod +x "$WORK/bin/claude-les"
cp "$XDG_CONFIG_HOME/cc-parallel/config" "$LC"; printf 'STATE_DIR=%q\nCLAUDE_BIN=claude-les\nLESSONS=on\n' "$LSD" >>"$LC"
lccp() { CC_PARALLEL_CONF="$LC" "$CCP" "$@"; }
llane() { CC_PARALLEL_CONF="$LC" CC_PARALLEL_LANE=A CC_PARALLEL_STATUS="$LSD/status" "$CCP" "$@"; }
LD="$LSD/lessons"
printf '# L1 · plain task\nDo it.\n' >"$HOME/Downloads/l1.md"; printf '# L2 · docs task\n**Tags:** docs\nWrite it.\n' >"$HOME/Downloads/l2.md"
lccp launch A l1.md opus task >/dev/null 2>&1
check "lessons: a kickoff says how to record a lesson, and gives none while none is active" bash -c "grep -q 'lesson --code L1 ' '$HOME/les-args' && ! grep -q 'Lessons from earlier' '$HOME/les-args'"
llane lesson --code L1 "Run make fmt before you commit;   CI rejects unformatted code." >/dev/null
llane lesson --code L1 --scope tag:docs "Docs pages need a front-matter title." >/dev/null
llane lesson --code L1 "run MAKE fmt before you commit, CI rejects unformatted code" >/dev/null
check "lessons: a lane records them in its log" test "$(grep -c ' L1 ' "$LSD/status/A.lesson")" -eq 3
check "lessons: at most LESSONS_PER_TASK per task" bash -c "! CC_PARALLEL_CONF='$LC' CC_PARALLEL_LANE=A CC_PARALLEL_STATUS='$LSD/status' '$CCP' lesson --code L1 'one more' 2>/dev/null"
lh="$(llane lesson --help 2>&1)"; lhc=$?
check "lessons: --help prints the usage, an option it does not know is refused, and neither is recorded" bash -c "[ $lhc = 0 ] && grep -q '^usage: cc-parallel lesson' <<<'$lh' && ! CC_PARALLEL_CONF='$LC' CC_PARALLEL_LANE=A CC_PARALLEL_STATUS='$LSD/status' '$CCP' lesson --code L7 --verbose 2>/dev/null && ! grep -Eq 'help|verbose' '$LSD/status/A.lesson'"
CC_PARALLEL_CONF="$LC" CC_PARALLEL_LANE=B CC_PARALLEL_STATUS="$LSD/status" "$CCP" lesson --code L7 -- "-j1 is needed for make test here" >/dev/null
check "lessons: after -- a lesson may start with a dash" grep -q ' L7 all -j1 is needed' "$LSD/status/B.lesson"; rm -f "$LSD/status/B.lesson"
printf '%s Sprint opus task -\n' "$(date +%s)" >"$LSD/status/B.sprint"; printf '1 Sprint all one\n2 Sprint all two\n3 Sprint all three\n' >"$LSD/status/B.lesson"
check "lessons: an earlier task with the same code does not use up this one's" bash -c "CC_PARALLEL_CONF='$LC' CC_PARALLEL_LANE=B CC_PARALLEL_STATUS='$LSD/status' '$CCP' lesson --code Sprint 'a fourth' >/dev/null 2>&1"
rm -f "$LSD/status/B.lesson" "$LSD/status/B.sprint"
check "lessons: a bad scope is refused" bash -c "! CC_PARALLEL_CONF='$LC' CC_PARALLEL_LANE=A CC_PARALLEL_STATUS='$LSD/status' '$CCP' lesson --code L9 --scope 'rm -rf' 'x' 2>/dev/null"
lccp lessons >"$WORK/lessons1.out" 2>&1
check "lessons: list moves new ones into proposed, a repeat (case and punctuation aside) once" bash -c "[ \"\$(grep -c '^- L' '$LD/proposed.md')\" -eq 2 ] && grep -q '^- L1 \[all\] Run make fmt before you commit; CI rejects unformatted code.  <!-- lane A · L1 · ' '$LD/proposed.md' && grep -q '^- L2 \[tag:docs\] ' '$LD/proposed.md'"
check "lessons: a proposed one is not active" bash -c "! grep -q '^- L' '$LD/lessons.md' && grep -q '0 active, 2 proposed' '$WORK/lessons1.out'"
check "lessons: a lane may not approve" bash -c "! CC_PARALLEL_CONF='$LC' CC_PARALLEL_LANE=A '$CCP' lessons approve L1 2>/dev/null"
check "lessons: nor may a wake run (LESSONS_REVIEW=you)" bash -c "! CC_PARALLEL_CONF='$LC' CC_PARALLEL_WAKE_RUN=1 '$CCP' lessons approve L1 2>/dev/null"
CC_PARALLEL_CONF="$LC" CC_PARALLEL_WAKE_RUN=1 "$CCP" lessons add "Ask before deleting a branch." >"$WORK/lessons-w.out" 2>&1
check "lessons: one a wake run adds is proposed" bash -c "grep -q '^- L3 \[all\] Ask before deleting' '$LD/proposed.md' && grep -q 'is proposed' '$WORK/lessons-w.out'"
lccp lessons approve L1 L2 >/dev/null && lccp lessons reject L3 >/dev/null
lccp lessons add --scope lane:B "Lane B builds with --release." >/dev/null
check "lessons: approve, reject and your own add" bash -c "grep -q '^- L1 ' '$LD/lessons.md' && grep -q '^- L2 ' '$LD/lessons.md' && grep -q '^- L4 \[lane:b\] ' '$LD/lessons.md' && grep -q '^- L3 ' '$LD/retired.md' && ! grep -q '^- L' '$LD/proposed.md'"
lccp launch A l1.md opus task >/dev/null 2>&1
check "lessons: a launch gets the ones that match it, and no other" bash -c "grep -q '^- Run make fmt before you commit' '$HOME/les-args' && ! grep -q 'front-matter' '$HOME/les-args' && ! grep -q 'release' '$HOME/les-args'"
check "lessons: the closed task counts the lessons it got (none), field 13" grep -Eq " A L1 opus task left [0-9]+ 0 0 0 0 - 0\$" "$LSD/status/sprints.log"
check "lessons: the launch notes which it gave" grep -qx L1 "$LSD/status/A.lessons-used"
sleep 1; llane "done" L1 >/dev/null; sleep 1
lccp launch A l2.md opus task >/dev/null 2>&1
check "lessons: a tagged task gets its tag's lesson first" bash -c "awk '/^- /' '$HOME/les-args' | head -n 1 | grep -q front-matter && grep -q '^- Run make fmt' '$HOME/les-args'"
check "lessons: a task that ran done scores its lessons" bash -c "grep -Eq ' A L1 opus task done [0-9]+ 0 0 0 0 - 1\$' '$LSD/status/sprints.log' && grep -qx 'L1 1 1 0 0' '$LD/stats'"
printf 'LESSONS_MAX=1\n' >>"$LC"; lccp launch A l2.md opus task >/dev/null 2>&1
check "lessons: LESSONS_MAX bounds a kickoff" test "$(grep -c '^- ' "$HOME/les-args")" -eq 1
lccp lessons >"$WORK/lessons2.out" 2>&1
check "lessons: list shows each one's record and the effect" bash -c "grep -q 'used 2: 1 done, 1 left' '$WORK/lessons2.out' && grep -q 'given lessons 2, 1 done (50%), 0 stop; given none 1, 0 done' '$WORK/lessons2.out'"
check "lessons: for shows what a launch would get" bash -c "CC_PARALLEL_CONF='$LC' '$CCP' lessons for B | grep -q 'release'"
lccp lessons drop L1 >/dev/null
llane lesson --code L5 "Run make fmt before you commit; CI rejects unformatted code." >/dev/null; lccp lessons >/dev/null 2>&1
check "lessons: a dropped one is retired and not proposed again" bash -c "grep -q '^- L1 ' '$LD/retired.md' && ! grep -q '^- L1 ' '$LD/lessons.md' && ! grep -q '^- L' '$LD/proposed.md'"
lccp status >"$WORK/lessons-status.out" 2>&1; lccp doctor >"$WORK/lessons-doctor.out" 2>&1
check "lessons: status and doctor show them" bash -c "grep -q '^lessons: 2 active, 0 proposed' '$WORK/lessons-status.out' && grep -q 'lessons on (review: you): 2 active' '$WORK/lessons-doctor.out'"
# Models per task: a task's "**Tags:**" line picks its model through MODEL_TAGS; MODEL_FLOOR raises or refuses what
# ranks below it. Its own state and prompt dir, and a claude that records its arguments.
MC="$XDG_CONFIG_HOME/cc-parallel/config-models"; MSD="$WORK/models-state"; MP="$WORK/models-prompts"; mkdir -p "$MSD/status" "$MP"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" >"$HOME/models-args"\n' >"$WORK/bin/claude-args"; chmod +x "$WORK/bin/claude-args"
cp "$XDG_CONFIG_HOME/cc-parallel/config" "$MC"
printf 'STATE_DIR=%q\nPROMPT_DIR=%q\nSESSION=no-such-session\nCLAUDE_BIN=%q\nMODELS="opus sonnet fable mystery"\nMODEL_TAGS="docs=sonnet hard=fable"\n' "$MSD" "$MP" "$WORK/bin/claude-args" >>"$MC"
md() { CC_PARALLEL_CONF="$MC" "$CCP" "$@"; }
printf '# MD1 · write the docs\n**Tags:** Docs, small\n' >"$MP/md1.md"; printf '# MD2 · the hard part\nTag: hard\n' >"$MP/md2.md"
printf '# MD3 · untagged\nNo tags here.\n' >"$MP/md3.md"; printf '# MD4 · unmapped\n**Tag:** misc\n' >"$MP/md4.md"
check "models: a task's Tags line picks its model" bash -c "CC_PARALLEL_CONF='$MC' '$CCP' model md1.md | grep -qx 'sonnet (tag docs) · tags: docs small · counted under: docs'"
check "models: the first mapped tag wins, Tag: works too" bash -c "CC_PARALLEL_CONF='$MC' '$CCP' model md2.md | grep -q '^fable (tag hard)'"
check "models: an untagged task runs DEFAULT_MODEL" bash -c "CC_PARALLEL_CONF='$MC' '$CCP' model md3.md | grep -qx 'opus (DEFAULT_MODEL) · tags: none · counted under: -'"
check "models: an unmapped tag runs DEFAULT_MODEL, counted under its tag" bash -c "CC_PARALLEL_CONF='$MC' '$CCP' model md4.md | grep -qx 'opus (DEFAULT_MODEL) · tags: misc · counted under: misc'"
check "models: a named model beats the tag" bash -c "CC_PARALLEL_CONF='$MC' '$CCP' model md1.md opus | grep -q '^opus (named)'"
md launch A md1.md >"$WORK/models-l1.out" 2>&1
check "models: launch with no model runs the tag's" bash -c "grep -A1 -x -- --model '$HOME/models-args' | grep -qx sonnet && grep -q 'MD1 · sonnet (tag docs)' '$WORK/models-l1.out'"
check "models: the task is opened under its tag" grep -q ' MD1 sonnet task docs$' "$MSD/status/A.sprint"
md launch A md2.md auto >/dev/null 2>&1
check "models: the next launch closes it in sprints.log with its tag" grep -Eq ' A MD1 sonnet task left [0-9]+ 0 0 0 0 docs$' "$MSD/status/sprints.log"
printf 'MODEL_FLOOR=opus\n' >>"$MC"
md launch A md1.md >"$WORK/models-l2.out" 2>&1
check "models: MODEL_FLOOR raises a tag's cheaper model, and says so" bash -c "grep -A1 -x -- --model '$HOME/models-args' | grep -qx opus && grep -q 'opus (tag docs; sonnet raised to MODEL_FLOOR)' '$WORK/models-l2.out'"
check "models: ... and a named one" bash -c "CC_PARALLEL_CONF='$MC' '$CCP' model md1.md sonnet | grep -q '^opus (named; sonnet raised to MODEL_FLOOR)'"
check "models: a stronger model than the floor is kept" bash -c "CC_PARALLEL_CONF='$MC' '$CCP' model md2.md | grep -q '^fable (tag hard)'"
check "models: a model MODEL_RANK does not name counts as below the floor" bash -c "CC_PARALLEL_CONF='$MC' '$CCP' model md3.md mystery | grep -q '^opus (named; mystery raised to MODEL_FLOOR)'"
printf 'MODEL_FLOOR_ACTION=refuse\n' >>"$MC"; rm -f "$HOME/models-args"
md launch A md1.md >"$WORK/models-l3.out" 2>&1; mrc=$?
check "models: MODEL_FLOOR_ACTION=refuse launches nothing below the floor" bash -c "[ $mrc != 0 ] && [ ! -e '$HOME/models-args' ] && grep -q 'not launched: sonnet (tag docs) is below MODEL_FLOOR opus' '$WORK/models-l3.out'"
check "models: queue refuses it too, and writes nothing" bash -c "! CC_PARALLEL_CONF='$MC' '$CCP' queue A md1.md >/dev/null 2>&1 && [ -z \"\$(ls '$MSD/relay/inbox' 2>/dev/null)\" ]"
md queue B md2.md >/dev/null 2>&1
check "models: with MODEL_TAGS set, queue's default model is auto" bash -c "cat '$MSD'/relay/inbox/B-*-launch.txt | grep -q '^md2.md auto task '"
md doctor >"$WORK/doctor-models.out" 2>&1
check "doctor: a tag whose model the floor refuses fails" grep -q '^FAIL  MODEL_TAGS: tag docs names sonnet, below MODEL_FLOOR opus: its tasks are refused' "$WORK/doctor-models.out"
check "doctor: names the floor" grep -q '^ok    MODEL_FLOOR opus (refuse)' "$WORK/doctor-models.out"
# The relay checks the floor before it launches: an inbox line written by hand for a model below it is rejected.
# Its own tmux session, lanes B and C at a shell, so the auto launch is typed and runs the recording claude.
sed_i 's/^SESSION=no-such-session$/SESSION=models/' "$MC"; rm -f "$HOME/models-args"
tmux new-session -d -s models -n B -e CC_PARALLEL_CONF="$MC"; tmux new-window -d -t models -n C -e CC_PARALLEL_CONF="$MC"
printf 'md1.md sonnet task %s\n' "$(sha256 "$MP/md1.md" | cut -c1-8)" >"$MSD/relay/inbox/C-20260101T000000-00-launch.txt"
md relay >/dev/null 2>&1 & mrelay=$!
check "models: the relay rejects a launch below MODEL_FLOOR" wait_for "[ -f '$MSD/relay/rejected/C-20260101T000000-00-launch.txt' ]"
check "... and logs why" grep -q 'REJECT C-20260101T000000-00-launch.txt: sonnet (named) is below MODEL_FLOOR opus' "$MSD/relay/log/relay.log"
check "... and launches an auto one by its tag" bash -c "$(declare -f wait_for); wait_for \"grep -A1 -x -- --model '$HOME/models-args' 2>/dev/null | grep -qx fable\""
kill "$mrelay" 2>/dev/null; wait "$mrelay" 2>/dev/null; tmux kill-session -t models 2>/dev/null
# status: each tag's tasks by the model that ran them, the better choice marked.
now_e=$(date +%s)
{ printf '%s A G1 sonnet task done %s 100 0 1000 20000 docs\n' $(( now_e - 900 )) $(( now_e - 4500 ))
  printf '%s A G2 sonnet task stop %s 1 1 1 1 docs\n' $(( now_e - 800 )) $(( now_e - 1000 ))
  printf '%s B G3 opus task done %s 100 0 1000 30000 docs\n' $(( now_e - 700 )) $(( now_e - 2500 ))
  printf '%s B G4 opus task done %s 100 0 1000 10000 docs\n' $(( now_e - 600 )) $(( now_e - 2400 ))
  printf '%s C G5 opus task done %s 1 1 1 1 hard\n' $(( now_e - 500 )) $(( now_e - 600 ))
  printf '%s C G6 opus task done %s 1 1 1 1\n' $(( now_e - 400 )) $(( now_e - 500 )); } >"$MSD/status/sprints.log"
md status >"$WORK/status-models.out" 2>&1
check "status: by tag and model, with the rate, time and tokens of a landed task" grep -Eq '^  docs +opus +2 +2 +0 +100%  0h30m +100/1k/20k +best$' "$WORK/status-models.out"
check "status: ... the other model for that tag beside it" grep -Eq '^  docs +sonnet +2 +1 +1 +50%  1h00m +100/1k/20k *$' "$WORK/status-models.out"
check "status: a tag one model ran is listed, unmarked; untagged lines are left out" bash -c "grep -Eq '^  hard +opus +1 +1 +0 +100% .*1 *\$' '$WORK/status-models.out' && [ \"\$(grep -c '^  [a-z][a-z]* \+\(opus\|sonnet\) \+[0-9]' '$WORK/status-models.out')\" -eq 3 ]"
# plan: one goal split across lanes. Its own state, prompt dir and a tmux session that does not exist (no lane busy).
PC="$XDG_CONFIG_HOME/cc-parallel/config-plan"; PS="$WORK/plan-state"; PP="$WORK/plan-prompts"; mkdir -p "$PS/status" "$PP"
cp "$XDG_CONFIG_HOME/cc-parallel/config" "$PC"; printf 'STATE_DIR=%q\nPROMPT_DIR=%q\nSESSION=no-such-session\nSTOP_GLOB=plan-stop/STOP.md\n' "$PS" "$PP" >>"$PC"
pl() { CC_PARALLEL_CONF="$PC" "$CCP" plan "$@"; }
check "plan: lists no plans at first" bash -c "CC_PARALLEL_CONF='$PC' '$CCP' plan | grep -q '^no plans in'"
P1="$PS/plans/P1"; mkdir -p "$P1"
printf '# P1-A1 · first half\n' >"$P1/P1-A1.md"; printf '# P1-A2 · second half\n' >"$P1/P1-A2.md"; printf '# P1-B · other part\n' >"$P1/P1-B.md"
cat >"$P1/plan.md" <<'EOF'
# Plan P1: one goal, two lanes
Prose for people is ignored.
lane A P1-A1.md opus task touch=src/a/**,tests/a/**
lane A P1-A2.md opus task touch=src/a/**
lane B P1-B.md sonnet sprint touch=src/b/**
EOF
check "plan check: a plan whose lanes touch different files passes" bash -c "CC_PARALLEL_CONF='$PC' '$CCP' plan check P1 | grep -q 'checks pass'"
check "plan show: the split, before it goes" bash -c "CC_PARALLEL_CONF='$PC' '$CCP' plan show P1 | grep -Eq '^  B +P1-B.md +sonnet +sprint +planned +src/b/\*\*'"
P2="$PS/plans/P2"; mkdir -p "$P2"; printf '# P2-A\n' >"$P2/P2-A.md"; printf '# P2-B\n' >"$P2/P2-B.md"
printf 'lane A P2-A.md opus task touch=src/**\nlane B P2-B.md opus task touch=src/b/x.rs\nlane Q P2-B.md haiku task\nlane C nope.md opus task touch=x\n' >"$P2/plan.md"
pl check P2 >"$WORK/plan-p2.out" 2>&1; prc=$?
check "plan check: lanes that may touch the same files refuse the plan, exit 1" bash -c "[ $prc = 1 ] && grep -q 'P2-A.md (lane A) and P2-B.md (lane B) may touch the same files' '$WORK/plan-p2.out'"
check "plan check: an unknown lane, a model not in MODELS, no touch=, a missing sprint file" bash -c "grep -q 'no lane Q' '$WORK/plan-p2.out' && grep -q \"model 'haiku'\" '$WORK/plan-p2.out' && grep -q 'line 3: no touch=' '$WORK/plan-p2.out' && grep -q \"'nope.md' is not in\" '$WORK/plan-p2.out'"
check "plan go: a plan that fails its checks queues nothing" bash -c "! CC_PARALLEL_CONF='$PC' '$CCP' plan go P2 2>/dev/null && [ -z \"\$(ls '$PS/relay/inbox' 2>/dev/null)\" ] && [ ! -e '$P2/go' ]"
mkdir -p "$PS/relay/inbox"; : >"$PS/relay/inbox/B-20260101T000000-00-relay.txt"
check "plan check: a lane with something waiting in the inbox is not free" bash -c "CC_PARALLEL_CONF='$PC' '$CCP' plan check P1 | grep -q 'lane B has a launch or relay waiting'"
rm -f "$PS/relay/inbox/B-20260101T000000-00-relay.txt"
printf 'P0 %s\n' "$(date +%s)" >"$PS/status/A.done"     # lane A's last task landed
pl go P1 >"$WORK/plan-go.out" 2>&1
check "plan go: copies the sprint files to PROMPT_DIR" bash -c "cmp -s '$P1/P1-A1.md' '$PP/P1-A1.md' && cmp -s '$P1/P1-B.md' '$PP/P1-B.md'"
check "plan go: a lane whose task landed gets --after-done; a free lane a plain launch" bash -c "grep -qx 'P1-A1.md opus task [0-9a-f]\{8\} next' '$PS'/relay/inbox/A-*-00-launch.txt && grep -qx 'P1-B.md sonnet sprint [0-9a-f]\{8\}' '$PS'/relay/inbox/B-*-launch.txt"
check "plan go: a lane's later sprint waits for its done" bash -c "grep -lx 'P1-A2.md opus task [0-9a-f]\{8\} next' '$PS'/relay/inbox/A-*-launch.txt >/dev/null && [ \"\$(ls '$PS'/relay/inbox/*-launch.txt | wc -l)\" -eq 3 ]"
check "plan go: a plan goes once" bash -c "! CC_PARALLEL_CONF='$PC' '$CCP' plan go P1 2>&1 | grep -q queued"
mv "$PS/status/A.done" "$PS/status/A.done.used"; printf '%s P1-A1 opus task\n' "$(date +%s)" >"$PS/status/A.sprint"   # as the relay and launch leave it
check "plan show: each sprint's state once it went" bash -c "CC_PARALLEL_CONF='$PC' '$CCP' plan show P1 | grep -Eq '^  A +P1-A1.md .* running ' && CC_PARALLEL_CONF='$PC' '$CCP' plan show P1 | grep -q '3 sprint(s), 1 running, 2 queued'"
check "status: one line per plan that went" bash -c "CC_PARALLEL_CONF='$PC' '$CCP' status 2>/dev/null | grep -q '^plan P1: 3 sprint(s), 1 running, 2 queued'"
# plan new: a headless planner round writes the plan (a stub planner here), and nothing launches.
cat >"$WORK/fake-planner" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$HOME/planner-args"; cat >"$HOME/planner-stdin"
d=""; while [ $# -gt 0 ]; do [ "$1" = --add-dir ] && [ -z "$d" ] && d="$2"; shift; done
if grep -q 'closing report of cc-parallel plan P1' "$HOME/planner-stdin"; then printf '# P1 report\n' >"$d/P1_REPORT.md"; exit 0; fi
printf '# G1-C · part one\n' >"$d/G1-C.md"; printf '# G1-D · part two\n' >"$d/G1-D.md"
printf '# Plan G1: two parts\nlane C G1-C.md opus task touch=one/**\nlane D G1-D.md opus task touch=two/**\n' >"$d/plan.md"
EOF
chmod +x "$WORK/fake-planner"
PC2="$XDG_CONFIG_HOME/cc-parallel/config-plan2"; cp "$PC" "$PC2"; printf 'CLAUDE_BIN=%q\n' "$WORK/fake-planner" >>"$PC2"
printf '# G1 · the goal\nDo two things.\n' >"$PP/GOAL_G1.md"
n_inbox=$(ls "$PS"/relay/inbox/*.txt | wc -l)
CC_PARALLEL_CONF="$PC2" "$CCP" plan new GOAL_G1.md >"$WORK/plan-new.out" 2>&1
check "plan new: the planner round writes the plan, and plan new shows it" bash -c "[ -f '$PS/plans/G1/goal.md' ] && grep -q 'checks pass: cc-parallel plan go G1' '$WORK/plan-new.out'"
check "plan new: the planner is told the free lanes and the busy ones" bash -c "grep -q '^Free lanes: C D E F\$' '$HOME/planner-stdin' && grep -q '^Busy lanes.*: A (.*inbox' '$HOME/planner-stdin'"
check "plan new: the planner runs headless on PLAN_MODEL, allowed to write only the plan's directory" bash -c "grep -qx -- '-p' '$HOME/planner-args' && grep -A1 -x -- '--model' '$HOME/planner-args' | grep -qx opus && grep -A1 -x -- '--permission-mode' '$HOME/planner-args' | grep -qx dontAsk && grep -qx 'Read,Grep,Glob,Edit(/$PS/plans/G1/\*\*)' '$HOME/planner-args'"
check "plan new: launches nothing" test "$(ls "$PS"/relay/inbox/*.txt | wc -l)" -eq "$n_inbox"
check "plan new: never writes over a plan" bash -c "! CC_PARALLEL_CONF='$PC2' '$CCP' plan new GOAL_G1.md 2>/dev/null"
# A plan whose every sprint landed is finished: the relay logs it, gives the wake a PLAN_DONE event, and starts the
# closing round, which writes the plan's report.
read -r p1since _ <"$PS/plans/P1/go"; rm -f "$PS/status/A.sprint"
{ printf '%s A P1-A1 opus task done %s 0 0 0 0\n' $((p1since + 5)) $((p1since + 1))
  printf '%s A P1-A2 opus task done %s 0 0 0 0\n' $((p1since + 9)) $((p1since + 5)); } >>"$PS/status/sprints.log"
PC3="$XDG_CONFIG_HOME/cc-parallel/config-plan3"; cp "$PC2" "$PC3"; printf 'PLAN_REPORT=off\nWAKE_CMD=true\n' >>"$PC3"
CC_PARALLEL_CONF="$PC3" "$CCP" plan watch
check "plan watch: a plan with a sprint still queued is not finished" test ! -e "$PS/plans/P1/finished"
printf '%s B P1-B sonnet sprint left %s 0 0 0 0\n' $((p1since + 9)) $((p1since + 2)) >>"$PS/status/sprints.log"
CC_PARALLEL_CONF="$PC3" "$CCP" plan watch
check "plan watch: once every sprint landed, the plan is finished and the relay log says so" bash -c "[ -e '$PS/plans/P1/finished' ] && grep -q 'PLAN P1 finished: 3 sprint(s), 2 done, 1 left' '$PS/relay/log/relay.log'"
check "plan watch: the wake gets a PLAN_DONE event" grep -q "EVENT - PLAN_DONE $PS/plans/P1" "$PS/relay/log/wake.log"
CC_PARALLEL_CONF="$PC3" "$CCP" plan watch
check "plan watch: a plan finishes once" test "$(grep -c 'PLAN P1 finished' "$PS/relay/log/relay.log")" -eq 1
CC_PARALLEL_CONF="$PC2" "$CCP" plan close P1 >"$WORK/plan-close.out" 2>&1
check "plan close: the closing round writes the plan's report" bash -c "[ -f '$PS/plans/P1/P1_REPORT.md' ] && grep -q 'P1-A2 (P1-A2.md): lane A, .*, done' '$PS/plans/P1/close-prompt.txt'"
check "plan close: it may write only the report" grep -qx "Read,Grep,Glob,Bash(git log \*),Bash(git show \*),Edit(/$PS/plans/P1/P1_REPORT.md)" "$HOME/planner-args"
# Adaptive check-ins: a lane that keeps landing is trusted, and its DONE waits quietly (WAKE_TRUSTED_QUIET).
CS="$WORK/cad-state"; mkdir -p "$CS/status" "$CS/wake"; CC3="$XDG_CONFIG_HOME/cc-parallel/config-cad"
cp "$XDG_CONFIG_HOME/cc-parallel/config" "$CC3"
printf 'STATE_DIR=%q\nWAKE_CMD=true\nWAKE_LANE_GLOBS=\nWAKE_GLOBAL_GLOBS=\nWAKE_TRUSTED_QUIET=DONE\nWAKE_BATCH_SLEEP=30\nSTOP_GLOB=cad-stop/STOP.md\n' "$CS" >>"$CC3"
e0=$(( $(date +%s) - 9000 ))
for c in 1 2 3; do printf '%s E K%s opus task done %s 0 0 0 0\n' $((e0 + c * 100)) "$c" $((e0 + c * 100 - 50)); done >"$CS/status/sprints.log"
printf '%s F K9 opus task stop %s 0 0 0 0\n%s F K8 opus task done %s 0 0 0 0\n' $((e0 + 10)) "$e0" $((e0 + 20)) $((e0 + 11)) >>"$CS/status/sprints.log"
CC_PARALLEL_CONF="$CC3" "$CCP" status >"$WORK/status-cad.out" 2>&1
check "status: names the trusted lanes, and how long their quiet events wait" grep -q '^trusted (3 or more tasks in a row ran done, no stop since):  E; their DONE events wait up to 4h for a wake' "$WORK/status-cad.out"
printf '%s E DONE %s\n' "$(date -u +%FT%TZ)" "$CS/status/E.done" >"$CS/wake/pending"
CC_PARALLEL_CONF="$CC3" "$CCP" wake-scan E
check "wake: a trusted lane's DONE alone starts no wake" test ! -d "$CS/wake/batch.d"
printf '%s E DONE %s\n' "$(date -u -d "@$(( $(date +%s) - 20000 ))" +%FT%TZ 2>/dev/null || date -u -r $(( $(date +%s) - 20000 )) +%FT%TZ)" "$CS/status/E.done" >"$CS/wake/pending"
CC_PARALLEL_CONF="$CC3" "$CCP" wake-scan E
check "wake: ... until it has waited TRUST_MAX_QUIET" test -d "$CS/wake/batch.d"
# Adaptive cadence (WAKE_ADAPTIVE): idle lanes with nothing queued make the batch hurry; while lanes work, a burst of
# events keeps the batch gathering, up to WAKE_BATCH_MAX. Its own state dir, lanes A-D, and a WAKE_CMD that logs.
AS="$WORK/ad-state"; mkdir -p "$AS/status" "$AS/wake" "$AS/relay/inbox"; CC4="$XDG_CONFIG_HOME/cc-parallel/config-ad"
cp "$XDG_CONFIG_HOME/cc-parallel/config" "$CC4"
printf 'STATE_DIR=%q\nLANES="A B C D"\nWAKE_LANE_GLOBS=\nWAKE_GLOBAL_GLOBS=\nWAKE_TRUSTED_QUIET=\nHOLD_FILE=\nWAKE_RETRIES=0\n' "$AS" >>"$CC4"
printf 'WAKE_CMD=%q\n' 'date +%s >>"$HOME/ad-runs"; grep -c "" "$WAKE_EVENTS_FILE" >>"$HOME/ad-events"' >>"$CC4"
printf 'WAKE_BATCH_SLEEP=6\nWAKE_BATCH_MAX=12\nWAKE_URGENT_SLEEP=1\nWAKE_MIN_GAP=600\nWAKE_URGENT_GAP=4\nWAKE_URGENT_IDLE=50\n' >>"$CC4"
ad() { CC_PARALLEL_CONF="$CC4" "$CCP" "$@"; }
ad_state() { local l s; for l in A B C D; do read -r s; [ "$s" = - ] && rm -f "$AS/status/$l" || echo "$s 0" >"$AS/status/$l"; done <<<"$(printf '%s\n' "$@")"; }
ad_event() { printf '%s %s STOP %s\n' "$(date -u +%FT%TZ)" "$1" "$AS/x" >>"$AS/wake/pending"; }
ad_runs() { grep -c '' "$HOME/ad-runs" 2>/dev/null || echo 0; }
ad_state working idle idle -; : >"$AS/relay/inbox/C-20261214T000000-launch.txt"   # C has a launch queued
ad status >"$WORK/status-ad.out" 2>&1
check "status: adaptive cadence counts only idle lanes with nothing queued, and only live lanes" grep -q '^  cadence: adaptive; 1 of 3 live lanes idle with nothing queued, so a batch gathers 6s after its last event (at most 12s), runs 600s apart' "$WORK/status-ad.out"
rm -f "$AS/relay/inbox/C-"*
ad status >"$WORK/status-ad.out" 2>&1
check "status: half the live lanes idle: the wake hurries" grep -q '^  cadence: adaptive; 2 of 3 live lanes sit idle with nothing queued, so a batch runs after 1s, runs 4s apart' "$WORK/status-ad.out"
date +%s >"$AS/wake/fires"   # a run just now: WAKE_MIN_GAP (600) would hold the next back; WAKE_URGENT_GAP (4) does not
t0=$(date +%s); ad_event B; ad wake-scan B
check "cadence: with lanes idle a batch runs soon, within WAKE_URGENT_GAP of the last run" wait_for "[ \"\$(ad_runs)\" = 1 ]" 40
check "... and logs why it hurried" grep -q 'WAKE hurries: 2 of 3 live lanes sit idle with nothing queued' "$AS/relay/log/wake.log"
check "... after the short gap, not the long one" test $(( $(tail -n 1 "$HOME/ad-runs") - t0 )) -le 8
wait_for "[ ! -d '$AS/wake/batch.d' ]"
ad_state working idle working working; : >"$AS/wake/fires"   # one of four idle: busy
t0=$(date +%s); ad_event B; ad wake-scan B
sleep 4; ad_event C; sleep 4; ad_event D   # each event would push the run 6 s on; WAKE_BATCH_MAX stops it at 12
check "cadence: while lanes work, a burst of events becomes one run" wait_for "[ \"\$(ad_runs)\" = 2 ] && [ ! -d '$AS/wake/batch.d' ]" 80
t1=$(tail -n 1 "$HOME/ad-runs")
check "... that waited past WAKE_BATCH_SLEEP for the later events, but no longer than WAKE_BATCH_MAX" bash -c "[ $((t1 - t0)) -ge 11 ] && [ $((t1 - t0)) -le 15 ] && [ \"\$(tail -n 1 '$HOME/ad-events')\" = 3 ]"
check "... and logs the burst" grep -q 'WAKE gathered a burst for 1[0-9]s' "$AS/relay/log/wake.log"
printf 'WAKE_ADAPTIVE=off\n' >>"$CC4"
ad status >"$WORK/status-ad.out" 2>&1
check "status: WAKE_ADAPTIVE=off shows the fixed cadence" grep -q '^  cadence: fixed; a batch gathers 6s, runs 600s apart' "$WORK/status-ad.out"
# Spend caps: a lane over its task or 24 h cap, or a plan over its own, is capped; the relay then sends it nothing.
BS="$WORK/bud-state"; mkdir -p "$BS/status"; BC="$XDG_CONFIG_HOME/cc-parallel/config-bud"
cp "$XDG_CONFIG_HOME/cc-parallel/config" "$BC"
printf 'STATE_DIR=%q\nLANES="A B C D"\nCLAUDE_BIN=true\nWAKE_LANE_GLOBS=\nWAKE_GLOBAL_GLOBS=\nWAKE_TRUSTED_QUIET=\nHOLD_FILE=\nWAKE_CMD=true\nWAKE_BATCH_SLEEP=600\n' "$BS" >>"$BC"
printf 'BUDGET_TOKENS=1.5k\nBUDGET_DAY_USD_B=1\nBUDGET_TOKENS_C=x9\nON_CHANGE=%q\n' 'echo "$LANE $STATE $EVENT" >>"$HOME/bud-onchange"' >>"$BC"
bud() { CC_PARALLEL_CONF="$BC" "$CCP" "$@"; }
b0=$(( $(date +%s) - 600 ))
printf '%s B1 opus task\n' "$b0" >"$BS/status/A.sprint"; printf 's1 %s\n' "$FX1" >"$BS/status/A.sessions"   # 4 + 1600 + 407 tokens
printf '%s B Q1 sonnet task done %s 100000 0 0 100000\n' $(( b0 + 100 )) "$b0" >"$BS/status/sprints.log"        # $1.20 at sonnet prices
printf '%s B Q0 sonnet task done %s 900000 0 0 900000\n' $(( b0 - 90000 )) $(( b0 - 91000 )) >>"$BS/status/sprints.log"   # over a day ago
bud budget >"$WORK/bud-show.out" 2>&1
check "budget: shows each lane's task and 24 h spend against its caps" grep -Eq '^  A +B1 opus +2k/1.5k +\$0.02 +2k +\$0.02 +ok$' "$WORK/bud-show.out"
check "budget: the 24 h count leaves out tasks that ended over a day ago, and prices by model" grep -Eq '^  B +0/1.5k +\$0.00 +200k +\$1.20/\$1.00 +ok$' "$WORK/bud-show.out"
check "budget: names a cap it cannot read" grep -q 'cannot read BUDGET_TOKENS (no cap)' "$WORK/bud-show.out"
check "budget: show writes nothing" bash -c "[ ! -e '$BS/status/A.spend' ] && [ ! -e '$BS/status/A.capped' ]"
bud budget watch
check "budget: a lane over its task's token cap is capped" grep -q '^[0-9]* task its task B1 used 2k tokens, over its cap of 1.5k$' "$BS/status/A.capped"
check "budget: a lane over its 24 h dollar cap is capped" grep -q '^[0-9]* day it used about \$1.20 in 24 h, over its cap of \$1.00$' "$BS/status/B.capped"
check "budget: the relay log says why, and how to lift it" grep -q 'CAP A (task): its task B1 used 2k tokens, over its cap of 1.5k; no launch or relay goes to it until cc-parallel budget lift A' "$BS/relay/log/relay.log"
check "budget: the wake gets a CAP event" grep -q " A CAP $BS/status/A.capped\$" "$BS/wake/pending"
check "budget: ON_CHANGE runs with STATE=capped" wait_for "grep -q '^A capped CAP$' '$HOME/bud-onchange'"
check "budget: the count is kept for the next check" test -s "$BS/status/A.spend"
bud budget watch
check "budget: a lane is capped once, not on every check" test "$(grep -c 'CAP A ' "$BS/relay/log/relay.log")" -eq 1
bud status >"$WORK/bud-status.out" 2>&1
check "status: names the capped lanes" grep -q '^budget: A capped (its task B1 used 2k tokens, over its cap of 1.5k); B capped' "$WORK/bud-status.out"
bud doctor >"$WORK/bud-doctor.out" 2>&1
check "doctor: warns of a capped lane and a cap it cannot read" bash -c "grep -q '^warn  lane A is capped' '$WORK/bud-doctor.out' && grep -q '^warn  lane C: cannot read BUDGET_TOKENS' '$WORK/bud-doctor.out'"
printf '{"session_id":"s-b","hook_event_name":"PreToolUse","tool_name":"Bash"}' | CC_PARALLEL_LANE=A CC_PARALLEL_STATUS="$BS/status" "$CCP" hook working 2>"$WORK/bud-hook.err"; hrc=$?
check "budget: with BUDGET_ACTION=hold the hooks let tools run" test "$hrc" = 0
printf 'BUDGET_ACTION=block\n' >>"$BC"
printf '{"session_id":"s-b","hook_event_name":"PreToolUse","tool_name":"Bash"}' | CC_PARALLEL_CONF="$BC" CC_PARALLEL_LANE=A CC_PARALLEL_STATUS="$BS/status" "$CCP" hook working 2>"$WORK/bud-hook.err"; hrc=$?
check "budget: with BUDGET_ACTION=block a capped lane's tool call is refused (exit 2), and Claude is told why" bash -c "[ $hrc = 2 ] && grep -q 'lane A is over its spend cap (its task B1 used 2k tokens' '$WORK/bud-hook.err'"
check "... and its state still shows working" grep -q '^working ' "$BS/status/A"
printf '{"session_id":"s-b","hook_event_name":"UserPromptSubmit"}' | CC_PARALLEL_CONF="$BC" CC_PARALLEL_LANE=A CC_PARALLEL_STATUS="$BS/status" "$CCP" hook working 2>/dev/null; hrc=$?
check "... but a prompt is never refused" test "$hrc" = 0
printf '{"session_id":"s-b","hook_event_name":"PreToolUse"}' | CC_PARALLEL_CONF="$BC" CC_PARALLEL_LANE=D CC_PARALLEL_STATUS="$BS/status" "$CCP" hook working 2>/dev/null; hrc=$?
check "... nor a lane that is not capped" test "$hrc" = 0
bud budget lift A >/dev/null
check "budget: lift uncaps a lane until its next launch" bash -c "[ ! -e '$BS/status/A.capped' ] && [ -e '$BS/status/A.lift' ]"
bud budget watch
check "budget: a lifted lane is not capped again" test ! -e "$BS/status/A.capped"
printf 'BUDGET_DAY_USD_B=5\n' >>"$BC"; bud budget watch
check "budget: a raised cap uncaps the lane" bash -c "[ ! -e '$BS/status/B.capped' ] && grep -q 'UNCAP B: back under its caps' '$BS/relay/log/relay.log'"
bud launch A t1.md opus task >/dev/null 2>&1
check "budget: a launch starts its task with no lift and no count" bash -c "[ ! -e '$BS/status/A.lift' ] && [ ! -e '$BS/status/A.spend' ]"
# A plan's cap counts every sprint of the plan since it went, the running ones too, and caps the lanes running them.
BP="$BS/plans/P9"; mkdir -p "$BP"; printf '# P9C1 · one\n' >"$BP/c1.md"; printf '# P9C2 · two\n' >"$BP/c2.md"; printf '# P9D · three\n' >"$BP/d.md"
printf 'lane C c1.md opus task touch=src/*\nlane C c2.md opus task touch=src/*\nlane D d.md opus task touch=docs/*\nbudget tokens=2500 usd=50\n' >"$BP/plan.md"
printf '%s x\n' "$b0" >"$BP/go"
printf '%s C P9C1 opus task done %s 1000 500 0 500\n' $(( b0 + 50 )) $(( b0 + 10 )) >>"$BS/status/sprints.log"
printf '%s C P9C1 opus task done %s 9000 9000 0 9000\n' $(( b0 - 5 )) $(( b0 - 50 )) >>"$BS/status/sprints.log"   # before the plan went
printf '%s P9C2 opus task\n' $(( b0 + 60 )) >"$BS/status/C.sprint"; printf 's1 %s\n' "$FX1" >"$BS/status/C.sessions"
bud budget >"$WORK/bud-plan.out" 2>&1
check "budget: a plan's spend is its sprints since it went, the running one included" grep -q '^plan P9: 4k tokens of 2.5k, about \$0.04 of \$50.00$' "$WORK/bud-plan.out"
bud budget watch
check "budget: a plan over its cap is capped, and so is the lane running its sprint" bash -c "[ -e '$BP/capped' ] && grep -q '^[0-9]* plan:P9 plan P9 used 4k tokens' '$BS/status/C.capped' && [ ! -e '$BS/status/D.capped' ]"
bud budget lift C >"$WORK/bud-lift.out"
check "budget: lifting the lane alone does not lift its plan's cap" bash -c "[ -e '$BS/status/C.capped' ] && grep -q 'lift that with cc-parallel budget lift --plan P9' '$WORK/bud-lift.out'"
bud budget lift --plan P9 >/dev/null; bud budget watch
check "budget: lift --plan uncaps the plan and its lanes for good" bash -c "[ ! -e '$BP/capped' ] && [ ! -e '$BS/status/C.capped' ] && [ -e '$BP/budget-lifted' ]"
mkdir -p "$WORK/gone"; cp "$CCP" "$WORK/gone/cc-parallel"
wait_for "[ \"\$(tmux display-message -p -t parallel:D '#{pane_current_command}')\" = bash ]"
tmux send-keys -t parallel:D "'$WORK/gone/cc-parallel' launch D t1.md opus task" Enter
wait_for "[ \"\$(tmux display-message -p -t parallel:D '#{pane_current_command}')\" = claude ]"
rm -rf "$WORK/gone"
"$CCP" doctor >"$WORK/doctor-gone.out" 2>&1; drc=$?
check "doctor fails when a lane's hooks run a cc-parallel that is gone" bash -c "[ $drc = 1 ] && grep -q \"^FAIL  lane D's hooks run $WORK/gone/cc-parallel, which is gone\" '$WORK/doctor-gone.out'"
tmux send-keys -t parallel:D /exit Enter
# The relay sends a capped lane nothing, and goes on once its caps are lifted.
check "budget: lane D is back at a shell" wait_for "[ \"\$(tmux display-message -p -t parallel:D '#{pane_current_command}')\" = bash ]"
printf '%s task its task T1 used 9M tokens, over its cap of 5M\n' "$(date +%s)" >"$XDG_STATE_HOME/cc-parallel/status/D.capped"
rm -f "$HOME/claude-args-D"; "$CCP" queue D t1.md opus task >/dev/null
check "budget: the relay holds a capped lane's launch, and says why" wait_for "grep -q 'HOLD D-[0-9T-]*-launch.txt: lane D is capped: its task T1 used 9M tokens, over its cap of 5M. Lift: cc-parallel budget lift D' '$XDG_STATE_HOME/cc-parallel/relay/log/relay.log'"
sleep 2; check "... and launches nothing" test ! -e "$HOME/claude-args-D"
"$CCP" budget lift D >/dev/null
check "budget: once lifted, the held launch goes" wait_for "[ -f '$HOME/claude-args-D' ]"
check "... and the new task starts uncapped" bash -c "[ ! -e '$XDG_STATE_HOME/cc-parallel/status/D.capped' ] && [ ! -e '$XDG_STATE_HOME/cc-parallel/status/D.lift' ]"
wait_for "[ \"\$(tmux display-message -p -t parallel:D '#{pane_current_command}')\" = claude ]"; tmux send-keys -t parallel:D /exit Enter

# Conflict radar: files two lanes have both changed (a lane's branch since the base, plus uncommitted and untracked
# files). Its own repo, lanes A B C, state dir and config; conflict-scan is what the relay runs every CONFLICT_EVERY polls.
CR="$WORK/cr-repo"; git init -q -b main "$CR"; git -C "$CR" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
CRS="$WORK/cr-state"; CRC="$XDG_CONFIG_HOME/cc-parallel/config-cr"
printf 'REPO=%q\nLANES="A B C"\nSTATE_DIR=%q\nWAKE_CMD=true\nWAKE_LANE_GLOBS=\nWAKE_GLOBAL_GLOBS=\nHOLD_FILE=\n' "$CR" "$CRS" >"$CRC"
cr() { CC_PARALLEL_CONF="$CRC" "$CCP" "$@"; }
cr init >/dev/null
CRL="$CRS/relay/log/relay.log"
gc_() { git -C "$1" -c user.email=t@example.com -c user.name=t "${@:2}"; }
cr conflict-scan
check "radar: lanes with no changes share no file" bash -c "[ -f '$CRS/status/conflicts' ] && [ ! -s '$CRS/status/conflicts' ]"
cr status >"$WORK/status-cr.out" 2>&1
check "status: says no two lanes have changed the same file, and names the base" grep -q '^overlaps: none, no two lanes have changed the same file (looked [0-9]*s ago, against main)' "$WORK/status-cr.out"
echo a >"$CR/shared.txt"                                                          # A: uncommitted, in the main checkout
echo b >"$CR-lanes/b/shared.txt"; gc_ "$CR-lanes/b" add shared.txt; gc_ "$CR-lanes/b" commit -qm b   # B: committed on its branch
echo n >"$CR-lanes/b/notes.md"; echo n >"$CR-lanes/c/notes.md"                   # B and C: untracked
mkdir -p "$CR/target/x-scratch/drafts" "$CR-lanes/c/target/x-scratch/drafts"       # every lane's STOP file is its own
: >"$CR/target/x-scratch/drafts/STOP_QUESTIONS.md"; : >"$CR-lanes/c/target/x-scratch/drafts/STOP_QUESTIONS.md"
for l in A B C; do touch "$CRS/status/$l"; done   # as the lanes' hooks do on each tool call: their lists are read again
cr conflict-scan
check "radar: a file one lane committed and another changed uncommitted is an overlap" grep -qx 'A B shared.txt' "$CRS/status/conflicts"
check "radar: an untracked file in two lanes is an overlap" grep -qx 'B C notes.md' "$CRS/status/conflicts"
check "radar: STOP files are never an overlap" bash -c "! grep -q STOP_QUESTIONS '$CRS/status/conflicts'"
check "radar: the relay log names each new pair and its files" bash -c "grep -q 'CONFLICT A B: 1 file(s) changed in both: shared.txt' '$CRL' && grep -q 'CONFLICT B C: 1 file(s) changed in both: notes.md' '$CRL'"
check "radar: a new pair is a CONFLICT wake event naming its file list" bash -c "grep -q ' - CONFLICT $CRS/status/conflicts.d/A-B\$' '$CRS/relay/log/wake.log' && grep -qx shared.txt '$CRS/status/conflicts.d/A-B'"
cr status >"$WORK/status-cr.out" 2>&1
check "status: lists each pair with its files" bash -c "grep -q '^overlaps: 2 pair(s) of lanes have changed the same files' '$WORK/status-cr.out' && grep -q '^  A and B: 1 file(s): shared.txt' '$WORK/status-cr.out'"
check "bar: a lane's status line names the lanes it overlaps" bash -c "LC_ALL=C CC_PARALLEL_CONF='$CRC' '$CCP' bar B | grep -q '<> A C'"
check "bar: the wall counts the overlaps" bash -c "CC_PARALLEL_CONF='$CRC' '$CCP' bar --wall A B C | grep -q '2 overlaps'"
check "bar: a lane with no overlap shows none" bash -c "! LC_ALL=C CC_PARALLEL_CONF='$CRC' '$CCP' bar A | grep -q '<> B C'"
n_ev="$(grep -c CONFLICT "$CRS/relay/log/wake.log")"; n_log="$(grep -c CONFLICT "$CRL")"
cr conflict-scan
check "radar: an unchanged overlap is logged and woken once, not on every look" bash -c "[ \"\$(grep -c CONFLICT '$CRS/relay/log/wake.log')\" = $n_ev ] && [ \"\$(grep -c CONFLICT '$CRL')\" = $n_log ]"
echo z >"$CR/z.txt"; echo z >"$CR-lanes/b/z.txt"; touch "$CRS/status/A" "$CRS/status/B"   # the hooks ran in lanes A and B
cr conflict-scan
check "radar: a pair that grows is logged again, with no second wake" bash -c "grep -q 'CONFLICT A B: now 2 file(s) changed in both: shared.txt, z.txt' '$CRL' && [ \"\$(grep -c CONFLICT '$CRS/relay/log/wake.log')\" = $n_ev ]"
cp "$CRS/status/conflicts" "$WORK/cr-before"; echo q >"$CR-lanes/c/shared.txt"; touch "$CRS/status/C"
cr conflicts --now >"$WORK/cr-now.out" 2>&1
check "conflicts --now reads git afresh" grep -q '^  A and C: 1 file(s): shared.txt' "$WORK/cr-now.out"
check "conflicts --now writes nothing" cmp -s "$CRS/status/conflicts" "$WORK/cr-before"
rm -f "$CR-lanes/c/shared.txt"
printf 'CONFLICT_IGNORE="notes.md"\n' >>"$CRC"
cr conflict-scan
check "radar: CONFLICT_IGNORE drops a file, and the pair it made clears" bash -c "! grep -q notes.md '$CRS/status/conflicts' && grep -q 'CONFLICT-CLEAR B C' '$CRL' && [ ! -e '$CRS/status/conflicts.d/B-C' ]"
gc_ "$CR" add shared.txt z.txt; gc_ "$CR" commit -qm a; touch "$CRS/status/A"    # A lands its change on main
cr conflict-scan
check "radar: once a file is in the base, the lane that landed it no longer counts it" bash -c "grep -q 'CONFLICT-CLEAR A B' '$CRL' && [ ! -s '$CRS/status/conflicts' ]"
gc_ "$CR" merge -q --no-edit parallel/b >/dev/null 2>&1; gc_ "$CR" checkout -q --theirs shared.txt 2>/dev/null; gc_ "$CR" commit -qam merge 2>/dev/null
echo b2 >"$CR/notes2.md"; echo b2 >"$CR-lanes/b/notes2.md"
cr conflict-scan
check "radar: a lane merged into main counts only what came after the merge" bash -c "grep -qx 'A B notes2.md' '$CRS/status/conflicts' && ! grep -q 'shared.txt' '$CRS/status/conflicts'"
CC_PARALLEL_CONF="$CRC" "$CCP" doctor >"$WORK/doctor-cr.out" 2>&1
check "doctor: names the radar's base" grep -q '^ok    the conflict radar measures each lane against main' "$WORK/doctor-cr.out"
printf 'CONFLICT_RADAR=off\n' >>"$CRC"; rm -f "$CRS/status/conflicts"; cr conflict-scan
check "radar: CONFLICT_RADAR=off looks at nothing" test ! -e "$CRS/status/conflicts"
# The relay looks on its own, every CONFLICT_EVERY polls (here every second poll, a poll a second).
printf 'CONFLICT_EVERY=2\n' >>"$XDG_CONFIG_HOME/cc-parallel/config"
kill "$(cat "$XDG_STATE_HOME/cc-parallel/relay/log/relay.pid")" 2>/dev/null; sleep 1; "$CCP" up >/dev/null
echo r >"$R-lanes/e/radar.txt"; echo r >"$R-lanes/f/radar.txt"; touch "$XDG_STATE_HOME/cc-parallel/status/E" "$XDG_STATE_HOME/cc-parallel/status/F"
check "relay: notes an overlap on its own and logs it" wait_for "grep -q 'CONFLICT E F: 1 file(s) changed in both: radar.txt' '$RL'" 60
rm -f "$R-lanes/e/radar.txt" "$R-lanes/f/radar.txt"; touch "$XDG_STATE_HOME/cc-parallel/status/E"
check "relay: ... and that it cleared" wait_for "grep -q 'CONFLICT-CLEAR E F' '$RL'" 60

# A reboot: the tmux server dies with Claude Code running in lanes B and C. `up` resumes both under a wrapper shell,
# which tmux names as the pane's command ("bash"), so the relay must look at the pane's foreground group, not the name.
# A launch with no exit then replaces the resumed session with a fresh one, and a relay after it reaches that session.
LOG="$XDG_STATE_HOME/cc-parallel/relay/log/relay.log"
for l in A D E F; do rm -f "$SD/$l.session" "$SD/$l.sessions"; done
for l in B C; do rm -f "$SD/$l.done" "$SD/$l.exited" "$HOME/claude-args-$l" "$HOME/claude-input-$l"; : >"$WORK/transcripts/s-$l.jsonl"; hook_json "$l" "boot-$l" "$WORK/transcripts/s-$l.jsonl"; done
printf 'HELD_WARN_MIN=1\n' >>"$XDG_CONFIG_HOME/cc-parallel/config"
tmux kill-server; sleep 1
n0=$(( $(grep -c '' "$LOG") + 1 ))
"$CCP" up >"$WORK/up-boot.out" 2>&1
check "reboot: up resumes the lanes' sessions" wait_for "grep -qx boot-B '$HOME/claude-args-B' 2>/dev/null && grep -qx boot-C '$HOME/claude-args-C' 2>/dev/null"
check "reboot: tmux names the resumed lanes' panes after their wrapper shell" bash -c "[ \"\$(tmux display-message -p -t parallel:C '#{pane_current_command}')\" = bash ]"
"$CCP" send C t1.md >/dev/null
check "reboot: a relay reaches a resumed session (seen as Claude Code, not bash)" wait_for "grep -q 'Read $HOME/Downloads/t1.md whole' '$HOME/claude-input-C' 2>/dev/null"
check "reboot: status shows the resumed lane's pane as Claude Code" bash -c "'$CCP' status | grep -q '^C .* claude '"
"$CCP" queue B t1.md sonnet sprint >/dev/null; "$CCP" send B t1.md >/dev/null
check "reboot: a launch with no exit ends the session up resumed" wait_for "grep -qx /exit '$HOME/claude-input-B' 2>/dev/null"
check "reboot: ... and starts a fresh one with the launch's prompt, not a resume" wait_for "grep -q 'lane B' '$HOME/claude-args-B' && ! grep -qx -- '--resume' '$HOME/claude-args-B'" 60
check "reboot: the launch line never reached the old session as a message" bash -c "! grep -q 'cc-parallel.* launch B' '$HOME/claude-input-B'"
check "reboot: the relay queued after the launch reaches the fresh session" wait_for "grep -q 'Read $HOME/Downloads/t1.md whole' '$HOME/claude-input-B' 2>/dev/null && [ \"\$(grep -c '' '$HOME/claude-input-B')\" -ge 2 ]" 60
check "reboot: the relay log says why the resumed session ended" bash -c "tail -n +$n0 '$LOG' | grep -q 'RESTORED B: ending the session up resumed'"
check "reboot: no relay or launch was held as 'not Claude Code'" bash -c "! tail -n +$n0 '$LOG' | grep -q 'not Claude Code'"
check "reboot: both relays were sent" test "$(tail -n +"$n0" "$LOG" | grep -c 'SENT [BC]-.*-relay.txt')" -eq 2
held="D-20261215T000000-relay.txt"; printf 't1.md %s\n' "$(sha256 "$HOME/Downloads/t1.md" | cut -c1-8)" >"$IN/$held"; touch -t "$(ago 120)" "$IN/$held"
check "a relay held past HELD_WARN_MIN gets one WARN line, with its reason" wait_for "grep -q 'WARN HELD $held for 2 min (over HELD_WARN_MIN=1): lane D is ' '$LOG'"
sleep 2; check "... once, though it is checked on every poll" test "$(grep -c "WARN HELD $held" "$LOG")" -eq 1
rm -f "$IN/$held"

# Machine pressure (HOLD_MIN_FREE_MB, HOLD_MAX_LOAD, HOLD_MAX_TEMP_C): readings come from files here, laid out as
# /proc and /sys lay them out, so the same checks run on Linux, macOS and WSL. Load is per core, as cc-parallel counts.
MP="$WORK/mp"; mkdir -p "$MP/tz0" "$MP/tz1" "$MP/tz2"
CORES="$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null)"; [[ "$CORES" =~ ^[1-9][0-9]*$ ]] || CORES=1
mp_set() { # free-MB load-per-core temp-C
  printf 'MemTotal:       16000000 kB\nMemFree:          100000 kB\nMemAvailable: %8d kB\n' "$(( $1 * 1024 ))" >"$MP/meminfo"
  printf '%s 0.50 0.40 1/200 999\n' "$(awk -v l="$2" -v c="$CORES" 'BEGIN { printf "%.2f", l * c }')" >"$MP/loadavg"
  echo "$(( $3 * 1000 ))" >"$MP/tz0/temp"; echo 0 >"$MP/tz1/temp"; echo 200000 >"$MP/tz2/temp"   # unwired, and bogus
}
mp_conf() { printf 'MEMINFO=%q\nLOADAVG=%q\nTHERMAL_GLOB=%q\n' "$MP/meminfo" "$MP/loadavg" "$MP/tz*/temp"; }
PS5="$WORK/mp-state"; CC5="$XDG_CONFIG_HOME/cc-parallel/config-mp"
{ cat "$XDG_CONFIG_HOME/cc-parallel/config"; printf 'STATE_DIR=%q\nHOLD_FILE=\nWAKE_CMD=\n' "$PS5"; mp_conf
  printf 'HOLD_MIN_FREE_MB=1024\nHOLD_MAX_LOAD=2\nHOLD_MAX_TEMP_C=80\n'; } >"$CC5"
mp() { CC_PARALLEL_CONF="$CC5" "$CCP" "$@"; }
mp_set 6000 0.25 61
mp status >"$WORK/status-mp.out" 2>&1
check "status: the machine's readings and the thresholds (an unwired and a bogus sensor are skipped)" grep -q '^machine: OK · free RAM 6000 MB · load 0.25/core · temp 61°C (holds under 1024 MB free, over 2 load/core, over 80°C)' "$WORK/status-mp.out"
mp_set 600 3 61
mp status >"$WORK/status-mp.out" 2>&1
check "status: a busy machine and why" grep -q '^machine: BUSY, launches wait: machine busy (free RAM under 1024 MB, load over 2 per core) · free RAM 600 MB · load 3.00/core' "$WORK/status-mp.out"
mp doctor >"$WORK/doctor-mp.out" 2>&1
check "doctor: each threshold with this machine's reading, and the busy machine" bash -c "grep -q '^ok    HOLD_MIN_FREE_MB=1024: this machine reads free RAM 600 MB' '$WORK/doctor-mp.out' && grep -q '^ok    HOLD_MAX_TEMP_C=80: this machine reads temperature 61°C' '$WORK/doctor-mp.out' && grep -q '^warn  machine busy (free RAM under 1024 MB, load over 2 per core): launches wait' '$WORK/doctor-mp.out'"
check "status and doctor leave no busy mark (they only read)" test ! -e "$PS5/machine-busy"
printf 'THERMAL_GLOB=%q\n' "$MP/none*/temp" >>"$CC5"; mp_set 6000 0.25 99
mp doctor >"$WORK/doctor-mp.out" 2>&1
check "doctor: a sensor this machine lacks is named and ignored, not held on" bash -c "grep -q '^warn  HOLD_MAX_TEMP_C=80: this machine has no temperature reading, so it is ignored' '$WORK/doctor-mp.out' && ! grep -q 'machine busy' '$WORK/doctor-mp.out'"
printf 'HOLD_MAX_LOAD=high\n' >>"$CC5"
mp doctor >"$WORK/doctor-mp.out" 2>&1; drc=$?
check "doctor fails on a threshold that is not a number, and it holds" bash -c "[ $drc = 1 ] && grep -q '^FAIL  machine hold (not a number: HOLD_MAX_LOAD=high): every launch holds' '$WORK/doctor-mp.out'"
check "with no thresholds set, status says the machine is not checked" bash -c "'$CCP' status | grep -q '^machine: not checked'"

# ... and in the relay: a busy machine holds launches, a cooldown follows, and launches then go one gap apart.
mp_set 500 0.25 50; printf 'FREE\n' >"$WORK/hold"
{ mp_conf; printf 'HOLD_MIN_FREE_MB=1024\nHOLD_MAX_LOAD=2\nHOLD_MAX_TEMP_C=80\nHOLD_COOLDOWN=4\nHOLD_LAUNCH_GAP=5\n'; } >>"$XDG_CONFIG_HOME/cc-parallel/config"
for l in B D; do tmux kill-window -t "parallel:$l"; rm -f "$HOME/claude-args-$l"; done
kill "$(cat "$XDG_STATE_HOME/cc-parallel/relay/log/relay.pid")" 2>/dev/null; sleep 1; n0="$(grep -c '' "$RL")"
"$CCP" up --no-restore >/dev/null
wait_for "tail -n +$((n0 + 1)) '$RL' | grep -q 'START relay'"
rl_new() { tail -n +$((n0 + 1)) "$RL"; }
check "the relay names its machine checks and this machine's readings" bash -c "tail -n +$((n0 + 1)) '$RL' | grep -q 'MACHINE checks: holds under 1024 MB free, over 2 load/core, over 80°C · free RAM 500 MB · load 0.25/core · temp 50°C\$'"
check "the relay logs MACHINE HOLD with the cause and the readings" wait_for "rl_new | grep -q 'MACHINE HOLD: machine busy (free RAM under 1024 MB) · free RAM 500 MB'"
wait_for "[ \"\$(tmux display-message -p -t parallel:B '#{pane_current_command}')\" = bash ] && [ \"\$(tmux display-message -p -t parallel:D '#{pane_current_command}')\" = bash ]"
"$CCP" queue B t1.md opus task >/dev/null; "$CCP" queue D t1.md opus task >/dev/null; sleep 4
check "a busy machine holds a queued launch" bash -c "[ ! -e '$HOME/claude-args-B' ] && [ ! -e '$HOME/claude-args-D' ]"
mp_set 450 0.25 50; sleep 3
check "... and logs the hold once, though the reading moved" test "$(rl_new | grep -c 'HOLD B-.*machine busy (free RAM under 1024 MB)')" -eq 1
mp_set 8000 0.25 95
check "a hot machine holds too" wait_for "rl_new | grep -q 'HOLD B-.*machine busy (temperature over 80°C)'"
mp_set 8000 0.25 50; tc="$(date +%s)"
check "back under every threshold: a cooldown holds first" wait_for "rl_new | grep -q 'HOLD B-.*machine cooling down (was temperature over 80°C'"
check "after the cooldown the first launch starts" wait_for "[ -e '$HOME/claude-args-B' ] || [ -e '$HOME/claude-args-D' ]" 60
t1="$(date +%s)"
check "... not before HOLD_COOLDOWN passed" test $((t1 - tc)) -ge 3
check "... and only one: the other waits HOLD_LAUNCH_GAP" bash -c "! { [ -e '$HOME/claude-args-B' ] && [ -e '$HOME/claude-args-D' ]; }"
check "the relay logs the wait for the gap" wait_for "rl_new | grep -q 'HOLD [BD]-.*waits 5s after the last launch (HOLD_LAUNCH_GAP)'" 60
check "... then the other starts" wait_for "[ -e '$HOME/claude-args-B' ] && [ -e '$HOME/claude-args-D' ]" 60
t2="$(date +%s)"
check "... one gap after the first" test $((t2 - t1)) -ge 4
check "the relay logs MACHINE FREE with the readings" grep -q 'MACHINE FREE · free RAM 8000 MB · load 0.25/core · temp 50°C' "$RL"
for l in B D; do tmux send-keys -t "parallel:$l" /exit Enter; done
sed_i -E '/^(HOLD_MIN_FREE_MB|HOLD_MAX_LOAD|HOLD_MAX_TEMP_C|HOLD_COOLDOWN|HOLD_LAUNCH_GAP|MEMINFO|LOADAVG|THERMAL_GLOB)=/d' "$XDG_CONFIG_HOME/cc-parallel/config"

# dash: the wall as a read-only web page. Its own state (lanes A-C), a relay outside tmux with DASH=on, then a LAN bind.
if command -v python3 >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
DS="$WORK/dash-state"; mkdir -p "$DS/status" "$DS/relay/inbox"; DC="$XDG_CONFIG_HOME/cc-parallel/config-dash"; DP=$(( 20000 + $$ % 20000 ))
cp "$XDG_CONFIG_HOME/cc-parallel/config" "$DC"
printf 'STATE_DIR=%q\nLANES="A B C"\nSESSION=no-such-session\nHOLD_FILE=\nWAKE_CMD=\nDASH=on\nDASH_PORT=%s\nDASH_EVERY=1\nDASH_TOKEN_FILE=%q\n' "$DS" "$DP" "$WORK/dash.token" >>"$DC"
dc() { CC_PARALLEL_CONF="$DC" "$CCP" "$@"; }
hc() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
echo "working $(date +%s)" >"$DS/status/A"; printf 'Opus 5.5 · T5 <b>bold</b> & "q"\n' >"$DS/status/A.label"; touch "$DS/status/A.code"
echo "idle $(date +%s)" >"$DS/status/B"; touch "$DS/status/B.done"
printf 't1.md opus task 12345678 next\n' >"$DS/relay/inbox/B-20261215T000000-00-launch.txt"
mkdir -p "$DS/relay/panes"; printf 'lane A secret pane text\n' >"$DS/relay/panes/A.txt"
dc dash render >/dev/null
DH="$DS/dash/index.html"
check "dash render: writes the page with the version and each lane's state" bash -c "grep -q '<p class=\"badge\"><b>PARALLEL v[0-9]' '$DH' && grep -q 'class=\"lane working\"' '$DH' && grep -q 'class=\"lane done\"' '$DH' && grep -q '1 working' '$DH'"
check "dash render: a task label is HTML-escaped" grep -q 'T5 &lt;b&gt;bold&lt;/b&gt; &amp; &quot;q&quot;' "$DH"
check "dash render: shows the inbox and what waits there" grep -q 'B-20261215T000000-00-launch.txt</b> t1.md opus task 12345678 next' "$DH"
check "dash render: no pane text, prompt text or config path on the page" bash -c "! grep -qE 'secret pane text|Do the thing|config-dash|--settings' '$DH'"
check "dash render: the page has no script and no form" bash -c "! grep -qiE '<script|<form' '$DH'"
mkdir -p "$DS/relay/log"; echo $$ >"$DS/relay/log/relay.pid"; echo 0.0.1 >"$DS/relay/log/relay.version"   # a live pid: a relay "running" an old version
dc dash render >/dev/null
check "dash render: a relay on another version turns the badge red, with what is installed" grep -q '<p class="badge old"><b>PARALLEL v0.0.1</b> installed v[0-9.]*: restart relay' "$DH"
rm -f "$DS/relay/log/relay.pid" "$DS/relay/log/relay.version"
check "dash: status says it is on and where" bash -c "CC_PARALLEL_CONF='$DC' '$CCP' status | grep -q '^dash:   on, http://127.0.0.1:$DP/'"
rm -f "$DH"
CC_PARALLEL_CONF="$DC" "$CCP" relay >/dev/null 2>&1 &
DRP=$!
check "dash: the relay with DASH=on writes the page and serves it on loopback" wait_for "[ \"\$(hc http://127.0.0.1:$DP/)\" = 200 ]" 60
check "dash: ... and logs where" grep -q "DASH serving http://127.0.0.1:$DP/" "$DS/relay/log/relay.log"
check "dash: it serves / alone (no other file of the state dir)" bash -c "[ \"\$(curl -s -o /dev/null -w '%{http_code}' --path-as-is http://127.0.0.1:$DP/../relay/panes/A.txt)\" = 404 ] && [ \"\$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$DP/server.pid)\" = 404 ]"
check "dash: it is read-only: POST is refused" test "$(hc -X POST http://127.0.0.1:$DP/)" = 405
check "dash: on loopback, a request for another host name is refused (DNS rebinding)" test "$(hc -H 'Host: evil.example' http://127.0.0.1:$DP/)" = 403
check "dash: no-store, no framing, a CSP that allows no script" bash -c "curl -sI http://127.0.0.1:$DP/ | tr -d '\r' | grep -q '^Cache-Control: no-store' && curl -sI http://127.0.0.1:$DP/ | grep -q \"default-src 'none'\" && curl -sI http://127.0.0.1:$DP/ | grep -q '^X-Frame-Options: DENY'"
DSP="$(cat "$DS/dash/server.pid" 2>/dev/null)"
kill "$DRP"; wait "$DRP" 2>/dev/null
check "dash: the server goes when the relay goes" wait_for "! kill -0 '${DSP:-0}' 2>/dev/null && [ \"\$(hc http://127.0.0.1:$DP/)\" = 000 ]" 40
DP2=$(( DP + 1 )); printf 'DASH_BIND=0.0.0.0\nDASH_PORT=%s\n' "$DP2" >>"$DC"
dc dash serve >"$WORK/dash-serve.out" 2>&1 &
DSV=$!
check "dash: a LAN bind makes a token file only its owner can read" wait_for "[ -s '$WORK/dash.token' ] && [ -z \"\$(find '$WORK/dash.token' -perm -004 -o -perm -040)\" ]" 40
wait_for "[ \"\$(hc http://127.0.0.1:$DP2/)\" != 000 ]" 40
TK="$(cat "$WORK/dash.token")"
check "dash: a LAN bind refuses a request with no token" test "$(hc http://127.0.0.1:$DP2/)" = 401
check "dash: ... and with a wrong one" test "$(hc "http://127.0.0.1:$DP2/?t=wrong-wrong-wrong-wrong")" = 401
check "dash: the token in the url sets a cookie and moves to /, out of the address bar" bash -c "curl -s -D - -o /dev/null 'http://127.0.0.1:$DP2/?t=$TK' | tr -d '\r' | grep -q '^Location: /$'"
check "dash: ... and the cookie then opens the page" test "$(hc -b "ccp_dash_$DP2=$TK" "http://127.0.0.1:$DP2/")" = 200
check "dash url: names the LAN address and the token" bash -c "CC_PARALLEL_CONF='$DC' '$CCP' dash url 2>/dev/null | grep -q ':$DP2/?t=$TK\$'"
check "dash: doctor finds the LAN bind with a private token" bash -c "CC_PARALLEL_CONF='$DC' '$CCP' doctor 2>/dev/null | grep -q '^ok    the dash listens on 0.0.0.0, with a token only you can read'"
kill "$DSV" 2>/dev/null; wait "$DSV" 2>/dev/null

# Controls: hold/release and pause/resume by hand, then the dash's buttons (DASH_CONTROLS=on), which go through the relay.
dc pause A "look at its branch" >/dev/null
check "pause: marks the lane and logs a CONTROL line" bash -c "[ -f '$DS/status/A.paused' ] && grep -q 'CONTROL pause A (from the cli: look at its branch)' '$DS/relay/log/relay.log'"
check "pause: status shows +PAUSED and who paused it" bash -c "CC_PARALLEL_CONF='$DC' '$CCP' status | grep -q '^A .*+PAUSED' && CC_PARALLEL_CONF='$DC' '$CCP' status | grep -q '^pause:  lane A paused from the cli'"
check "pause: an unknown lane is refused" bash -c "! CC_PARALLEL_CONF='$DC' '$CCP' pause Z 2>/dev/null"
dc hold "db migration" >/dev/null
check "hold: status shows the hand hold" bash -c "CC_PARALLEL_CONF='$DC' '$CCP' status | grep -q '^hold:   HAND HOLD, launches wait: held by hand from the cli .*: db migration'"
HF3="$WORK/dash-hold.txt"; echo HOLD >"$HF3"; printf 'HOLD_FILE=%q\n' "$HF3" >>"$DC"
check "release: lifts the hand hold, says HOLD_FILE still holds, and leaves that file alone" bash -c "CC_PARALLEL_CONF='$DC' '$CCP' release | grep -q 'HOLD_FILE still holds' && [ ! -e '$DS/hold.hand' ] && [ \"\$(cat '$HF3')\" = HOLD ]"
printf 'HOLD_FILE=\n' >>"$DC"
DP3=$(( DP + 2 )); printf 'DASH_BIND=127.0.0.1\nDASH_PORT=%s\nDASH_CONTROLS=on\nPOLL=1\n' "$DP3" >>"$DC"
printf 't2.md opus task 12345678\n' >"$DS/relay/inbox/A-20261215T000001-00-launch.txt"
rm -f "$DS/dash/index.html"
CC_PARALLEL_CONF="$DC" "$CCP" relay >/dev/null 2>&1 &
DRP=$!
check "controls: the relay serves the page" wait_for "[ \"\$(hc http://127.0.0.1:$DP3/)\" = 200 ]" 60
check "pause: the relay holds a paused lane's launch" wait_for "grep -q 'HOLD A-20261215T000001-00-launch.txt: lane A is paused' '$DS/relay/log/relay.log'" 40
TK="$(cat "$WORK/dash.token")"; CK="ccp_dash_$DP3"
check "controls: without the token the page has no button, and says how to sign in" bash -c "curl -s http://127.0.0.1:$DP3/ | grep -q 'Controls are on' && ! curl -s http://127.0.0.1:$DP3/ | grep -qiE '<form|__CSRF__'"
check "controls: the token url sets a cookie for this port" bash -c "curl -s -D - -o /dev/null 'http://127.0.0.1:$DP3/?t=$TK' | tr -d '\r' | grep -q '^Set-Cookie: $CK=$TK;.*HttpOnly; SameSite=Strict'"
check "controls: signed in, the page has Resume for the paused lane and a form key" wait_for "curl -s -b '$CK=$TK' http://127.0.0.1:$DP3/ | grep -q 'value=\"resume\"' && ! curl -s -b '$CK=$TK' http://127.0.0.1:$DP3/ | grep -q __CSRF__" 40
CSRF="$(curl -s -b "$CK=$TK" "http://127.0.0.1:$DP3/" | sed -n 's/.*name="csrf" value="\([0-9a-f]*\)".*/\1/p' | head -n 1)"
check "controls: POST with no token is refused" test "$(hc -d "action=resume&lane=A&csrf=$CSRF" http://127.0.0.1:$DP3/control)" = 401
check "controls: POST without the form key is refused (forged click)" test "$(hc -b "$CK=$TK" -d "action=resume&lane=A" http://127.0.0.1:$DP3/control)" = 403
check "controls: POST from another origin is refused" test "$(hc -H 'Origin: http://evil.example' -b "$CK=$TK" -d "action=resume&lane=A&csrf=$CSRF" http://127.0.0.1:$DP3/control)" = 403
check "controls: an unknown action or lane is refused" bash -c "[ \"\$(curl -s -o /dev/null -w '%{http_code}' -b '$CK=$TK' -d 'action=launch&lane=A&csrf=$CSRF' http://127.0.0.1:$DP3/control)\" = 400 ] && [ \"\$(curl -s -o /dev/null -w '%{http_code}' -b '$CK=$TK' -d 'action=pause&lane=Z&csrf=$CSRF' http://127.0.0.1:$DP3/control)\" = 400 ]"
check "controls: Resume goes to the relay (303 back to the page)" test "$(hc -H "Origin: http://127.0.0.1:$DP3" -b "$CK=$TK" -d "action=resume&lane=A&csrf=$CSRF" http://127.0.0.1:$DP3/control)" = 303
check "controls: the relay applies it and logs it from the dash" wait_for "[ ! -e '$DS/status/A.paused' ] && grep -q 'CONTROL resume A (from the dash)' '$DS/relay/log/relay.log'" 40
check "controls: a bearer token works for scripts (hold, 202)" test "$(hc -H "Authorization: Bearer $TK" -d action=hold http://127.0.0.1:$DP3/control)" = 202
check "controls: ... and the relay holds launches by hand" wait_for "[ -f '$DS/hold.hand' ] && grep -q 'CONTROL hold (from the dash)' '$DS/relay/log/relay.log'" 40
check "controls: the page then offers Release" wait_for "curl -s -b '$CK=$TK' http://127.0.0.1:$DP3/ | grep -q 'HELD BY HAND'" 40
printf 'pause A; rm -rf /\n' >"$DS/relay/control/zz-bad.req"
check "controls: the relay rejects a request file that is not ACTION [LANE]" wait_for "[ ! -e '$DS/relay/control/zz-bad.req' ] && grep -q 'CONTROL rejected zz-bad.req' '$DS/relay/log/relay.log'" 40
kill "$DRP"; wait "$DRP" 2>/dev/null
dc release >/dev/null; rm -f "$DS/relay/inbox/A-20261215T000001-00-launch.txt"
else echo "skip dash tests (needs python3 and curl)"; fi

# report: tasks and spend from sprints.log and each lane's current task, over a window or for one plan. Read-only.
RS="$WORK/report-state"; mkdir -p "$RS/status"; RC="$XDG_CONFIG_HOME/cc-parallel/config-report"
cp "$XDG_CONFIG_HOME/cc-parallel/config" "$RC"; printf 'STATE_DIR=%q\nLANES="A B C"\nSESSION=no-such-session\nHOLD_FILE=\nWAKE_CMD=\nSTOP_GLOB=\n' "$RS" >>"$RC"
rc_() { CC_PARALLEL_CONF="$RC" "$CCP" "$@"; }
NS=$(date +%s)
{ echo "$((NS - 90000)) A T1 opus task done $((NS - 97200)) 100000 200000 3000000 50000 backend"
  echo "$((NS - 7200)) A T2 opus task stop $((NS - 9000)) 20000 50000 400000 10000 -"
  echo "$((NS - 3600)) B T3 sonnet task done $((NS - 7200)) 300000 100000 2000000 80000 docs"
  echo "$((NS - 40 * 86400)) C T0 opus task done $((NS - 40 * 86400 - 60)) 1 1 1 1 -"; } >"$RS/status/sprints.log"
echo "$((NS - 600)) T9 opus task -" >"$RS/status/C.sprint"
find "$RS" -type f | sort >"$WORK/report-before"
rc_ report >"$WORK/report.out" 2>&1
check "report: totals over the window, the running task included (and the 40-day-old one left out)" grep -q '^4 task(s): 2 done, 1 stop, 0 left, 1 running; 67% of those that ended landed' "$WORK/report.out"
check "report: tokens and an estimate at PRICE_<model>" grep -q '910k tokens (fresh input + cache writes + output), about \$5.46, \$2.73 per task done' "$WORK/report.out"
check "report: by lane, by model, by day and each task" bash -c "grep -qE '^  A +2 +1 +1 +0 +0 +50% +2h30m +430k +\\\$3.61' '$WORK/report.out' && grep -qE '^  sonnet +1 +1 ' '$WORK/report.out' && grep -q '^By day' '$WORK/report.out' && grep -qE '^  now +C +T9 +opus +running' '$WORK/report.out'"
check "report: writes nothing" bash -c "find '$RS' -type f | sort | diff -q '$WORK/report-before' - >/dev/null"
check "report --lane --md: Markdown tables for one lane" bash -c "CC_PARALLEL_CONF='$RC' '$CCP' report --lane B --md | grep -q '^| 2026-[0-9-]* [0-9:]* | B | T3 | sonnet | done | 1h00m | 480k | \\\$1.85 |\$'"
check "report: a bad --days or lane is refused" bash -c "! CC_PARALLEL_CONF='$RC' '$CCP' report --days 0 2>/dev/null && ! CC_PARALLEL_CONF='$RC' '$CCP' report --lane Z 2>/dev/null"
RP="$RS/plans/P1"; mkdir -p "$RP"; printf '# T2 · fix\n' >"$RP/t2.md"; printf '# T3 · docs\n' >"$RP/t3.md"; printf '# T8 · later\n' >"$RP/t8.md"
printf 'budget tokens=1M usd=10\nlane A t2.md opus task touch=src/*\nlane B t3.md sonnet task touch=docs/*\nlane C t8.md opus task touch=x/*\n' >"$RP/plan.md"
echo "$((NS - 20000)) x" >"$RP/go"
rc_ report P1 >"$WORK/report-p1.out" 2>&1
check "report CODE: the plan's spend against its budget" grep -q '^spend: 560k tokens of a cap of 1M (56%), about \$2.46 of a cap of \$10.00 (25%)' "$WORK/report-p1.out"
check "report CODE: each sprint's state and cost, a queued one at zero" bash -c "grep -qE '^  A +t2.md +T2 +opus +stop +1 +0h30m +80k' '$WORK/report-p1.out' && grep -qE '^  C +t8.md +T8 +opus +queued +0 ' '$WORK/report-p1.out'"
check "report: the window lists the plan" bash -c "CC_PARALLEL_CONF='$RC' '$CCP' report | grep -q '^  P1: 3 sprint(s)'"
check "report: an unknown plan is refused" bash -c "! CC_PARALLEL_CONF='$RC' '$CCP' report NOPE 2>/dev/null"

check "nothing in the inbox was deleted: every file is in sent/ or rejected/" test "$(ls "$XDG_STATE_HOME/cc-parallel/relay/inbox"/*.txt 2>/dev/null | wc -l)" -eq 0

# Autostart: install writes a user service (a LaunchAgent on macOS) for this config and enables it; run waits while
# HOLD_FILE says anything but FREE (fail-closed: a missing file waits too), then brings the session up; remove takes
# the file away. systemctl, loginctl and launchctl are stubs that record their arguments.
for t in systemctl loginctl launchctl; do
  cat >"$WORK/bin/$t" <<STUB
#!/bin/sh
echo "$t \$*" >>"\$HOME/svc-args"
case "\$*" in *is-enabled*) echo enabled ;; *is-active*) echo inactive ;; *show-user*) echo no ;; esac
exit 0
STUB
  chmod +x "$WORK/bin/$t"
done
"$CCP" autostart status >"$WORK/as-status0.out" 2>&1
check "autostart: off by default" grep -q '^autostart: off for session parallel' "$WORK/as-status0.out"
TMUX_TMPDIR="$TMUX_TMPDIR" "$CCP" autostart install >"$WORK/as-install.out" 2>&1; arc=$?
if [ "$(uname -s)" = Darwin ]; then
  AF="$HOME/Library/LaunchAgents/io.github.tjag01.cc-parallel-parallel.plist"
  check "autostart install (macOS): writes a LaunchAgent that runs autostart run at login" bash -c "[ $arc = 0 ] && grep -q '<string>$CCP</string><string>autostart</string><string>run</string>' '$AF' && grep -q '<key>RunAtLoad</key><true/>' '$AF'"
  check "autostart install (macOS): the agent carries this config and PATH" bash -c "grep -q '<key>CC_PARALLEL_CONF</key><string>$XDG_CONFIG_HOME/cc-parallel/config</string>' '$AF' && grep -q '<key>PATH</key>' '$AF'"
  if command -v plutil >/dev/null; then check "autostart install (macOS): the plist is valid" plutil -lint "$AF"; fi
else
  AF="$XDG_CONFIG_HOME/systemd/user/cc-parallel-parallel.service"
  check "autostart install: writes a user service that runs autostart run" bash -c "[ $arc = 0 ] && grep -qx 'ExecStart=\"$CCP\" autostart run' '$AF'"
  check "autostart install: the service carries this config, PATH and tmux socket dir" bash -c "grep -qx 'Environment=\"CC_PARALLEL_CONF=$XDG_CONFIG_HOME/cc-parallel/config\"' '$AF' && grep -q '^Environment=\"PATH=' '$AF' && grep -qx 'Environment=\"TMUX_TMPDIR=$TMUX_TMPDIR\"' '$AF'"
  check "autostart install: stopping the unit never kills tmux, and a long hold does not block boot" bash -c "grep -qx KillMode=process '$AF' && grep -qx Type=simple '$AF' && grep -qx RemainAfterExit=yes '$AF' && grep -qx WantedBy=default.target '$AF'"
  check "autostart install: enables it with systemctl --user, and does not start it" bash -c "grep -qx 'systemctl --user enable cc-parallel-parallel.service' '$HOME/svc-args' && ! grep -q 'systemctl --user start' '$HOME/svc-args'"
  check "autostart install: says lingering is off and how to turn it on" grep -q 'lingering is off' "$WORK/as-install.out"
  if command -v systemd-analyze >/dev/null 2>&1 && systemd-analyze --help 2>/dev/null | grep -q verify; then
    check "autostart install: systemd-analyze verify accepts the unit" bash -c "systemd-analyze --user verify '$AF' 2>&1 | grep -v -i 'not found\|bus\|executable' | { ! grep -qi 'error\|invalid\|unknown'; }"
  fi
fi
check "autostart status: installed" bash -c "'$CCP' autostart status | grep -q '^autostart: installed for session parallel'"

# A second config, session "boot", whose hold file is missing at first: autostart run waits, then comes up on FREE.
BC="$WORK/boot.conf"; HF="$WORK/boot-hold.txt"; rm -f "$HF"
{ grep -v '^SESSION=\|^STATE_DIR=\|^HOLD_FILE=' "$XDG_CONFIG_HOME/cc-parallel/config"
  printf 'SESSION=boot\nSTATE_DIR=%s\nHOLD_FILE=%s\nRESTORE_SESSIONS=off\nAUTOSTART_POLL=1\n' "$WORK/boot-state" "$HF"; } >"$BC"
CC_PARALLEL_CONF="$BC" "$CCP" autostart run >"$WORK/as-run.out" 2>&1 &
apid=$!
sleep 3
check "autostart run: a missing hold file waits (fail-closed)" bash -c "! tmux has-session -t =boot 2>/dev/null && kill -0 $apid && grep -q 'waiting: machine hold ($HF missing' '$WORK/boot-state/relay/log/autostart.log'"
echo HOLD >"$HF"; sleep 3
check "autostart run: HOLD waits" bash -c "! tmux has-session -t =boot 2>/dev/null && kill -0 $apid && grep -q 'waiting: machine hold ($HF says HOLD)' '$WORK/boot-state/relay/log/autostart.log'"
echo FREE >"$HF"
check "autostart run: FREE brings the session up" wait_for "tmux has-session -t =boot 2>/dev/null" 40
wait "$apid"; arc=$?
check "autostart run: up ran and exited 0, logged" bash -c "[ $arc = 0 ] && grep -q 'up exited 0' '$WORK/boot-state/relay/log/autostart.log' && grep -q 'up: created session boot' '$WORK/boot-state/relay/log/autostart.log'" || sed 's/^/     /' "$WORK/boot-state/relay/log/autostart.log"
check "autostart run: the session's relay runs on its own config (one tmux server, two configs)" wait_for "[ -f '$WORK/boot-state/relay/log/relay.pid' ] && kill -0 \$(cat '$WORK/boot-state/relay/log/relay.pid')"
check "autostart run: the session carries CC_PARALLEL_CONF for windows made later" bash -c "tmux show-environment -t =boot CC_PARALLEL_CONF | grep -qx 'CC_PARALLEL_CONF=$BC'"
check "autostart run: every lane window and the relay are there" bash -c "for l in A B C D E F relay; do tmux list-windows -t =boot -F '#{window_name}' | grep -qx \$l || exit 1; done"
CC_PARALLEL_CONF="$BC" "$CCP" autostart run >/dev/null 2>&1; arc=$?
check "autostart run: a second run on a session that is up is harmless" bash -c "[ $arc = 0 ] && [ \"\$(tmux list-windows -t =boot | wc -l)\" -eq \"\$(tmux list-windows -t =boot -F '#{window_name}' | sort -u | wc -l)\" ]"
tmux kill-session -t =boot; kill "$(cat "$WORK/boot-state/relay/log/relay.pid")" 2>/dev/null

"$CCP" autostart remove >"$WORK/as-remove.out" 2>&1
check "autostart remove: the file is gone" bash -c "[ ! -e '$AF' ] && grep -q 'keep running' '$WORK/as-remove.out'"
[ "$(uname -s)" = Darwin ] || check "autostart remove: disables the unit" grep -qx 'systemctl --user disable cc-parallel-parallel.service' "$HOME/svc-args"
check "autostart: unknown subcommand fails" bash -c "! '$CCP' autostart bogus 2>/dev/null"

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
