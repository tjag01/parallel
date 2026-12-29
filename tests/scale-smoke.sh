#!/usr/bin/env bash
# tests/scale-smoke.sh: lanes that follow capacity (docs/CAPACITY.md), end to end, with a stub claude and a stand-in
# `ssh` as in remote-smoke.sh. Memory is a fake /proc/meminfo here. What matters most: a lane is parked only when
# nothing on it is unfinished, and parking never removes a worktree, a branch or a commit.
# Needs tmux, git and tar. Run from the repo root: bash tests/scale-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-scale.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp   # tmux socket paths are capped at ~100 bytes
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpl.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
RTMUX="$(mktemp -d "${T%/}/ccpr.XXXX")" || { echo "no directory for the other machine's tmux server" >&2; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR
export XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
RH="$WORK/rhome"
mkdir -p "$HOME/Downloads" "$RH" "$WORK/bin" "$XDG_CONFIG_HOME/cc-parallel"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-60}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
rtmux() { TMUX_TMPDIR="$RTMUX" tmux "$@"; }
BG=""
finish() { for p in $BG; do kill "$p" 2>/dev/null; done; tmux kill-server 2>/dev/null; rtmux kill-server 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT

cat >"$WORK/bin/ssh" <<EOF
#!/usr/bin/env bash
while [ \$# -gt 0 ]; do case "\$1" in -o|-p|-i|-l|-F|-J) shift 2 ;; --) shift; break ;; -*) shift ;; *) break ;; esac; done
h="\$1"; shift
if [ "\$h" != box ] || [ -e "$WORK/down" ]; then echo "ssh: connect to host \$h port 22: Connection refused" >&2; exit 255; fi
cd "$RH" && exec env -u TMUX HOME="$RH" TMUX_TMPDIR="$RTMUX" sh -c "\$*"
EOF
# The stub claude: it exits on /exit, but with $HOME/busy-<lane> it asks first, as Claude Code does while background
# work runs, and Escape leaves it running.
mkdir -p "$WORK/stub"; cp "$(command -v bash)" "$WORK/stub/claude"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$WORK/stub/claude" "$WORK/stub/claude.sh" >"$WORK/bin/claude"
cat >"$WORK/stub/claude.sh" <<'EOF'
printf '%s\n' "$@" >"$HOME/claude-args-$CC_PARALLEL_LANE"
while IFS= read -r line; do
  if [ "$line" = "/exit" ]; then
    [ -e "$HOME/busy-$CC_PARALLEL_LANE" ] || exit 0
    echo "1. Exit and stop tasks"; IFS= read -r -s -n 1 k; clear; [ "$k" = $'\e' ] && echo escaped >>"$HOME/escaped-$CC_PARALLEL_LANE"
  fi
done
EOF
chmod +x "$WORK/bin/ssh" "$WORK/bin/claude"
export PATH="$WORK/bin:$PATH"

R="$WORK/repo"; L="$R-lanes"
git init -q -b main "$R"; echo one >"$R/f"; printf 'target/\n' >"$R/.gitignore"; git -C "$R" add .; git -C "$R" commit -q -m init
git clone -q "$R" "$RH/proj"
mem() { printf 'MemTotal: 64000000 kB\nMemAvailable: %s kB\n' "$(( $1 * 1024 ))" >"$WORK/meminfo.new"; mv "$WORK/meminfo.new" "$WORK/meminfo"; }   # free MB
CONF="$XDG_CONFIG_HOME/cc-parallel/config"
conf() { # extra lines on stdin
  { cat <<EOF
REPO="$R"
LANES="A B"
PROMPT_DIR="$HOME/Downloads"
POLL=1
AUTO_UPDATE=off
CLAUDE_BIN="$WORK/bin/claude"
REMOTE_CLAUDE_BIN="$WORK/bin/claude"
MEMINFO="$WORK/meminfo"
SCALE_LANE_MB=6000
SCALE_KEEP_MB=4000
SCALE_MIN_DISK_GB=0
SCALE_MAX_LOAD=99
EOF
    cat; } >"$CONF"
}
S="$XDG_STATE_HOME/cc-parallel"; ST="$S/status"; RL="$S/relay/log/relay.log"
has_window() { tmux list-windows -t parallel -F '#{window_name}' 2>/dev/null | grep -qx "$1"; }
task() { printf '# %s · %s\n%s\n' "$1" "$1" "${2:-Do it.}" >"$HOME/Downloads/$1.md"; }
old() { printf '%s %s hook\n' "$2" "$(( $(date +%s) - 7200 ))" >"$ST/$1"; }   # LANE STATE, two hours ago

echo "--- by hand, on this machine"
mem 30000; conf </dev/null
"$CCP" init >/dev/null 2>&1; "$CCP" up >/dev/null
check "SCALE is off by default: status does not mention it" bash -c "! '$CCP' status | grep -q '^scale:'"
out="$("$CCP" scale)"; check "scale shows this machine's room" grep -q '^local: 0 of 2 extra lane(s) · free memory 30000 MB.*room for another (6000 MB each)' <<<"$out"
out="$("$CCP" scale add)"
check "scale add makes lane X1" grep -q "added lane X1 on local: $L/x1" <<<"$out"
check "... a worktree on its own branch" test "$(git -C "$L/x1" symbolic-ref --short HEAD)" = parallel/x1
check "... with a window" has_window X1
check "status lists it as a lane" bash -c "'$CCP' status | grep -q '^X1 .*$L/x1'"
check "the running relay takes it as a lane (no restart)" bash -c "sleep 3; '$CCP' queue X1 none.md 2>&1 | grep -q usage"
out="$("$CCP" scale add)"
check "the first lane's memory counts as taken, so 30000 MB has room for a second" grep -q "added lane X2" <<<"$out"
out="$("$CCP" scale add 2>&1)"; check "SCALE_MAX is kept" grep -q 'the most allowed' <<<"$out"
"$CCP" scale park X2 >/dev/null; check "an unused lane is parked" test "$?" -eq 0
mem 21000
out="$("$CCP" scale add 2>&1)"; check "memory promised to lanes just added is not promised again" grep -q 'not enough memory.*promised' <<<"$out"
{ sed 's|^LANES=.*|LANES="Q"|' "$CONF"; printf 'SESSION=other\nSTATE_DIR="%s"\n' "$WORK/other-state"; } >"$WORK/other.conf"
out="$(CC_PARALLEL_CONF="$WORK/other.conf" "$CCP" scale add 2>&1)"
check "... nor by another session on this machine" grep -q 'not enough memory.*promised' <<<"$out"
: >"$XDG_STATE_HOME/cc-parallel-capacity/taken"
mem 9000; out="$("$CCP" scale add 2>&1)"; check "no lane is added without the memory for it" grep -q 'not enough memory: a lane needs 6000 MB' <<<"$out"
mem 30000

echo "--- parking never loses work"
out="$("$CCP" scale park A 2>&1)"; check "a lane of LANES is never parked" grep -q 'only extra lanes are parked' <<<"$out"
echo x >"$L/x1/new"; out="$("$CCP" scale park X1 2>&1)"
check "an untracked file keeps the lane" grep -q 'lane X1 stays: it has 1 changed or untracked file' <<<"$out"
echo two >"$L/x1/f"; git -C "$L/x1" add .; git -C "$L/x1" commit -q -m one; echo three >"$L/x1/f"; git -C "$L/x1" commit -qam two
W1="$(git -C "$L/x1" rev-parse HEAD)"
out="$("$CCP" scale park X1 2>&1)"; check "commits not on main keep the lane" grep -q 'stays: it has 2 commit(s) not on main yet' <<<"$out"
check "... and it is still there" bash -c "tmux list-windows -t parallel -F '#{window_name}' | grep -qx X1 && '$CCP' status | grep -q '^X1 '"
if git -C "$R" merge-tree --write-tree main main >/dev/null 2>&1; then git -C "$R" merge -q --squash parallel/x1 >/dev/null; git -C "$R" commit -q -m squashed
else git -C "$R" merge -q parallel/x1; fi   # git before 2.38 cannot tell a squash landed (the lane would stay)
task T0; printf 'T0 %s\n' "$(date +%s)" >"$ST/X1.sprint"; printf '%s T0 opus task -\n' "$(date +%s)" >"$ST/X1.sprint"
out="$("$CCP" scale park X1 2>&1)"; check "a task that has not run done keeps the lane" grep -q 'its task T0 has not run done' <<<"$out"
sleep 1; "$CCP" 'done' T0 --lane X1 >/dev/null
task T9; "$CCP" pause X1 >/dev/null; "$CCP" send X1 T9.md >/dev/null
out="$("$CCP" scale park X1 2>&1)"; check "a file waiting in its inbox keeps the lane" grep -q 'a launch or relay waits for it' <<<"$out"
rm -f "$S/relay/inbox/X1-"*; out="$("$CCP" scale park X1 2>&1)"; check "a pause keeps the lane" grep -q 'you paused it' <<<"$out"
"$CCP" resume X1 >/dev/null
echo 'review X1-abc' >"$ST/X1.gate"; mkdir -p "$S/reviews/X1-abc"; echo queued >"$S/reviews/X1-abc/state"
out="$("$CCP" scale park X1 2>&1)"; check "work in review keeps the lane" grep -q 'a review or a landing waits on it' <<<"$out"
rm -f "$ST/X1.gate"; echo approve >"$S/reviews/X1-abc/state"
(cd "$L/x1" && exec sleep 300) >/dev/null 2>&1 & BG="$BG $!"
sleep 0.5; out="$("$CCP" scale park X1 2>&1)"; check "a process running in it (a build) keeps the lane" grep -q "lane X1 stays: pid $! still runs in it" <<<"$out"
kill $! 2>/dev/null; wait $! 2>/dev/null
out="$("$CCP" scale park X1 2>&1)"; check "landed (squashed), done and idle: it is parked" grep -q "parked lane X1; its worktree stays at $L/x1" <<<"$out"
check "its window is closed" bash -c "! tmux list-windows -t parallel -F '#{window_name}' | grep -qx X1"
check "its worktree and branch are still there, at the same commit" test "$(git -C "$L/x1" rev-parse parallel/x1)" = "$W1"
check "its task's record is kept" grep -q ' X1 T0 opus task done ' "$ST/sprints.log"
check "its state files are gone" bash -c "! ls '$ST' | grep -q '^X1'"
mkdir -p "$L/x1/target/debug"; echo o >"$L/x1/target/debug/o"
: >"$XDG_STATE_HOME/cc-parallel-capacity/taken"
"$CCP" scale add >/dev/null
check "the next lane reuses the worktree, on main" test "$(git -C "$L/x1" rev-parse HEAD)" = "$(git -C "$R" rev-parse main)"
check "... with its build cache" test -f "$L/x1/target/debug/o"
check "... and the commits it moved away from keep a ref" test "$(git -C "$R" rev-parse "refs/cc-parallel/parked/x1-${W1:0:12}")" = "$W1"
"$CCP" scale park X1 >/dev/null
echo mine >"$L/x1/mine"; "$CCP" scale add >/dev/null
check "a parked worktree you have since changed is left alone; another is used" bash -c "[ -f '$L/x1/mine' ] && '$CCP' status | grep -q '^X2 '"
rm -f "$L/x1/mine"; "$CCP" scale park X2 >/dev/null
echo 'GC_GLOBS="target/debug"; GC_MIN_AGE_MIN=0' >>"$CONF"; sleep 1
out="$("$CCP" gc --dry-run)"; check "gc still covers a parked lane's caches" grep -q "would remove $L/x1/target/debug" <<<"$out"

echo "--- the relay, SCALE=on"
: >"$XDG_STATE_HOME/cc-parallel-capacity/taken"; tmux kill-server; sleep 1
conf <<EOF
SCALE=on
SCALE_WAIT=2
SCALE_GAP=5
SCALE_IDLE_MIN=0
SCALE_KEEP_RETRY=4
TASK_LANES=all
EOF
task T1
"$CCP" up >/dev/null
for l in A B; do cp "$WORK/stub/claude" "$WORK/stub/x" 2>/dev/null; tmux send-keys -t "parallel:$l" "CC_PARALLEL_LANE=$l claude" Enter; printf 'working %s hook\n' "$(date +%s)" >"$ST/$l"; done
"$CCP" tasks add T1.md >/dev/null
check "every lane busy: one is added for it" wait_for "grep -q 'SCALE added lane X1 on local for T1.md' '$RL'" 120
check "the task starts there" wait_for "[ -f '$HOME/claude-args-X1' ]" 80
wait_for "[ ! -e '$S/relay/inbox/X1-'*launch.txt ]"
old X1 working; sleep 6; check "a working lane is not parked" has_window X1
touch "$HOME/busy-X1"; sleep 1; CC_PARALLEL_LANE=X1 "$CCP" 'done' T1 >/dev/null; printf 'idle %s hook\n' "$(date +%s)" >"$ST/X1"
check "done and idle, but with background work in its session: the relay's /exit is taken back" wait_for "grep -q 'SCALE keeps lane X1: Claude Code has background work' '$RL'" 120
check "... with Escape, so the work goes on" wait_for "[ -s '$HOME/escaped-X1' ]"
check "... and the lane stays" has_window X1
PK="$(grep -c 'SCALE parked lane X1' "$RL")"; rm -f "$HOME/busy-X1"
check "once that has ended, it is parked by itself" wait_for "[ \"\$(grep -c 'SCALE parked lane X1' '$RL')\" -gt $PK ]" 160
check "... its session ended and its window closed" bash -c "! tmux list-windows -t parallel -F '#{window_name}' | grep -qx X1"
check "the relay goes on without it" bash -c "sleep 3; '$CCP' status | grep -q '^scale:  on, extra lanes: none'"
mem 5000; task T2; "$CCP" tasks add T2.md >/dev/null
check "no memory: it says why once, and adds nothing" wait_for "grep -q 'SCALE T2.md waits for a lane, and none can be added: local: not enough memory' '$RL'" 80
check "status says so too" bash -c "'$CCP' status | grep -q '^scale:.*T2.md waits'"
"$CCP" hold >/dev/null; mem 30000; sleep 6
check "under a hold nothing is added" bash -c "! grep -q 'SCALE added.*T2' '$RL'"
"$CCP" tasks cancel T2 >/dev/null; "$CCP" release >/dev/null

echo "--- another machine"
conf_mac() { conf <<EOF
SCALE=$1
SCALE_WAIT=2
SCALE_GAP=5
SCALE_IDLE_MIN=0
SCALE_KEEP_RETRY=4
SCALE_PROBE_EVERY=2
SCALE_STABLE=$2
MACHINES="mac"
MACHINE_HOST_mac="box"
MACHINE_REPO_mac="$RH/proj"
MACHINE_LANE_MB_mac=10
MACHINE_KEEP_MB_mac=10
MACHINE_BATTERY_mac=on
MACHINE_TAGS_mac="ios"
HOLD_MIN_FREE_MB=4000
HOLD_COOLDOWN=0
$3
TASK_LANES=all
EOF
}
conf_mac off 300 ""
task P1; task P2 '**Tags:** ios'; task P3 '**Machine:** local'
"$CCP" scale probe; out="$("$CCP" scale pick P2.md)"
check "a machine that has only just answered gets no lane" grep -q 'mac: answering for less than SCALE_STABLE' <<<"$out"
conf_mac off 0 ""
out="$("$CCP" scale)"; check "scale shows the other machine's reading" grep -Eq '^mac \(box\): 0 of 1 extra lane\(s\) · free memory [0-9]+ MB' <<<"$out"
mem 5000
check "short of memory here: the task goes to the other machine" bash -c "'$CCP' scale pick P1.md | grep -q 'P1.md would get a lane on mac'"
mem 900000
check "more room here: it stays here" bash -c "'$CCP' scale pick P1.md | grep -q 'a lane on local'"
check "a tag bound to the machine goes there anyway" bash -c "'$CCP' scale pick P2.md | grep -q 'a lane on mac'"
mem 5000
check "a task bound here waits for room here" bash -c "'$CCP' scale pick P3.md | grep -q 'no machine now: local: not enough memory.*mac: the task is bound to local'"
conf_mac off 0 'MERGE_QUEUE=on'
check "with the merge queue on, unbound code work stays where the queue covers it" bash -c "'$CCP' scale pick P1.md | grep -q 'mac: review, hand-over and the merge queue do not cover'"
check "... but a read-only task may go" bash -c "'$CCP' scale pick P1.md ground | grep -q 'a lane on mac'"
touch "$WORK/down"; "$CCP" scale probe
check "a closed machine gets no lane" bash -c "'$CCP' scale pick P2.md | grep -q 'mac: does not answer'"
rm -f "$WORK/down"; "$CCP" scale probe
"$CCP" doctor >"$WORK/doctor" 2>&1; check "doctor checks the machine" grep -q '^ok    machine mac: box answers, with Claude Code, tmux and the clone' "$WORK/doctor"

git -C "$R" commit -q --allow-empty -m newer
conf_mac on 0 'GC_GLOBS="target/debug"; GC_MIN_AGE_MIN=0'; tmux kill-server; sleep 1; "$CCP" up >/dev/null
for l in A B; do tmux send-keys -t "parallel:$l" "CC_PARALLEL_LANE=$l claude" Enter; printf 'working %s hook\n' "$(date +%s)" >"$ST/$l"; done
mem 3000; "$CCP" tasks add P1.md >/dev/null
check "the relay adds a lane on the other machine" wait_for "grep -q 'SCALE added lane mac1 on mac for P1.md' '$RL'" 120
check "... a worktree of its clone, at origin's newest main" test "$(git -C "$RH/proj-lanes/mac1" rev-parse HEAD)" = "$(git -C "$R" rev-parse main)"
check "its launch starts there while this machine is short of memory" wait_for "[ -f '$RH/claude-args-mac1' ]" 100
"$CCP" queue A P3.md opus task --exit >/dev/null
check "... which still holds a launch here" wait_for "grep -q 'HOLD A-.*machine busy (free RAM under 4000 MB)' '$RL'"
rm -f "$S/relay/inbox/A-"*
RS="$RH/.local/state/cc-parallel-remote/parallel/status"
wait_for "grep -q starting '$ST/mac1' 2>/dev/null"
git -C "$RH/proj-lanes/mac1" commit -q --allow-empty -m wip; echo w >"$RH/proj-lanes/mac1/w"; git -C "$RH/proj-lanes/mac1" add w; git -C "$RH/proj-lanes/mac1" commit -qm w
sleep 1; printf 'P1 %s\n' "$(date +%s)" >"$RS/mac1.done"; printf 'idle %s hook\n' "$(date +%s)" >"$RS/mac1"
check "unlanded commits there keep the lane" wait_for "grep -q 'SCALE keeps lane mac1: it has 2 commit(s) not on' '$RL'" 120
check "... and its session" rtmux has-session -t =parallel-lane-mac1
git -C "$R" pull -q "$RH/proj-lanes/mac1" parallel/mac1 2>/dev/null
check "once they land, it is parked" wait_for "grep -q 'SCALE parked lane mac1' '$RL'" 160
check "... its session there is closed" bash -c "! TMUX_TMPDIR='$RTMUX' tmux has-session -t =parallel-lane-mac1 2>/dev/null"
check "... its worktree there stays" test -f "$RH/proj-lanes/mac1/w"
mkdir -p "$RH/proj-lanes/mac1/target/debug"; echo o >"$RH/proj-lanes/mac1/target/debug/o"; sleep 1
"$CCP" scale gc >"$WORK/gc.out" 2>&1
check "scale gc collects build caches there" bash -c "grep -q '^mac: gc: removed $RH/proj-lanes/mac1/target/debug' '$WORK/gc.out' && [ ! -e '$RH/proj-lanes/mac1/target/debug' ]"

check "the relay logged no script error of its own (an update that did would be taken back)" bash -c "[ -f '$S/relay/log/relay.err' ] && ! grep -E 'cc-parallel: line [0-9]+:' '$S/relay/log/relay.err'"

echo "--- settings"
conf <<<'SCALE=on
SCALE_LANE_MB=lots
MACHINES="mac"'
out="$("$CCP" scale 2>&1)"; check "a setting that is not a number is named, and nothing is added" bash -c "grep -q 'SCALE_LANE_MB=lots is not a whole number' <<<'$out' && ! '$CCP' scale add 2>/dev/null"
check "a machine without a host is named" grep -q 'MACHINE_HOST_mac is not set' <<<"$out"

echo "scale-smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
