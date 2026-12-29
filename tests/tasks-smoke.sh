#!/usr/bin/env bash
# tests/tasks-smoke.sh: the shared task queue (TASK_LANES). A task added without a lane goes to a free lane that takes
# shared tasks, and to no other; high priority first; one that needs another waits until that one's commits are on main
# (merged, squashed or landed by the merge queue), or goes to the lane whose branch has them; one whose Files meet another
# lane's open task or unlanded change waits; a lane with work of its own, paused, stopped half way or busy is left
# alone; a launch its lane never starts comes back in line; add, cancel, let, lanes, waiting, status, doctor; issues
# share the same line. Needs tmux, git and python3. Run from the repo root: bash tests/tasks-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-tq.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccptq.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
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

# A stub claude: records its arguments; /exit ends it.
cp "$(command -v bash)" "$WORK/stub/claude"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$WORK/stub/claude" "$WORK/stub/claude.sh" >"$WORK/bin/claude"; chmod +x "$WORK/bin/claude"
cat >"$WORK/stub/claude.sh" <<'STUB'
printf '%s\n' "$@" >>"$HOME/claude-args-$CC_PARALLEL_LANE"
while IFS= read -r line; do [ "$line" = /exit ] && exit 0; done
STUB
cat >"$WORK/bin/gh" <<STUB
#!/bin/sh
case "\$*" in *"api user"*) echo '{"login":"tjag"}' ;; *issues\\?*) cat "$WORK/issues.json" ;; *) echo '{}' ;; esac
STUB
chmod +x "$WORK/bin/gh"; echo '[]' >"$WORK/issues.json"
export PATH="$WORK/bin:$PATH"

R="$WORK/repo"; git init -q -b main "$R"
mkdir -p "$R/src" "$R/docs"; printf 'one\n' >"$R/src/a.txt"; printf 'two\n' >"$R/docs/b.md"
G -C "$R" add -A && G -C "$R" commit -q -m init
"$CCP" init --repo "$R" --lanes 4 >/dev/null   # lanes A B C D; only B and C take shared tasks
C="$XDG_CONFIG_HOME/cc-parallel/config"
printf 'POLL=1\nCLAUDE_BIN=%q\nWAKE_CMD=true\nWAKE_BATCH_SLEEP=1\n' "$WORK/bin/claude" >>"$C"
S="$XDG_STATE_HOME/cc-parallel"; ST="$S/status"; Q="$S/tasks"; LOG="$S/relay/log/relay.log"; P="$HOME/Downloads"
B="$R-lanes/b"; CL="$R-lanes/c"
f() { local c="$1"; shift; { printf '# %s · a task\n' "$c"; printf '%s\n' "$@"; } >"$P/$c.md"; }   # CODE HEADER-LINE...
commit() { mkdir -p "$(dirname "$1/$2")"; printf '%s\n' "$3" >"$1/$2" && G -C "$1" add -A && G -C "$1" commit -q -m "$2: $3"; }   # DIR FILE TEXT
done_() { sleep 1; "$CCP" "done" "$2" --lane "$1" >/dev/null; }
code() { tr -d '[:space:]' <"$ST/$1.code" 2>/dev/null; }
why() { "$CCP" tasks | grep -A1 "^  $1 " | tail -n 1; }
runs() { [ "$(code "$1")" = "$2" ] && grep -qs "/$2.md " "$HOME/claude-args-$1"; }   # LANE CODE

# 1. Off by default; doctor and add once it is on.
f T1 '**Files:** src/*'
check "off by default: add refuses and says how to turn it on" bash -c "'$CCP' tasks add T1.md 2>&1 | grep -q 'set TASK_LANES'"
check "status says nothing about it while off" bash -c "! '$CCP' status | grep -q '^tasks:'"
printf 'TASK_LANES="B C"\n' >>"$C"
check "doctor names the lanes that take shared tasks" bash -c "'$CCP' doctor | grep -q '^ok    the shared queue gives tasks to lanes B C'"
f T2 '**After:** T1'
f T3 '**Files:** src/a.txt' '**Priority:** low'
f T4 '**Files:** docs/*' '**Priority:** high'
check "add puts a task in line" bash -c "'$CCP' tasks add T3.md | grep -q '^in line: T3 (T3.md, task, low priority)'"
"$CCP" tasks add "$P/T1.md" >/dev/null   # by its path too
check "queue any does too, and a task without Files is told so" bash -c "'$CCP' queue any T2.md | grep -q 'no \*\*Files:\*\* line'"
check "a task that would wait for itself is refused" bash -c "printf '# T1 · a task\n**After:** T2\n' >'$P/T1x.md'; '$CCP' tasks add T1x.md 2>&1 | grep -q 'would wait for itself'"
check "a second file with a waiting code is refused" bash -c "printf '# T1 · a task\n' >'$P/T1x.md'; '$CCP' tasks add T1x.md 2>&1 | grep -q 'T1 already waits in the queue as T1.md'"
check "a lane that takes no shared tasks cannot be asked for" bash -c "'$CCP' tasks add T4.md --lanes D 2>&1 | grep -q 'none of its Lanes (D) is in TASK_LANES'"
"$CCP" tasks add T4.md >/dev/null

# 2. The relay gives them out: T4 (high) first, then T1; T3 meets T1's Files, T2 needs T1.
"$CCP" up >/dev/null; wait_for "[ -f '$S/relay/log/heartbeat' ]"
check "the high priority task goes first, to lane B" wait_for "runs B T4"
check "the next goes to lane C, ahead of the low one" wait_for "runs C T1"
check "the kickoff says to start from the base" bash -c "grep -q 'came from the shared queue.*git rebase main' '$HOME/claude-args-C'"
"$CCP" "done" T4 --lane B >/dev/null   # B is free again: nothing it may take
check "a task whose Files meet lane C's open task waits, with B free" wait_for 'why T3 | grep >/dev/null "overlap lane C.s open task T1 (src/\*)"'
check "a task that needs T1 waits for it" wait_for 'why T2 | grep >/dev/null "T1 is running in lane C"'
check "lanes A and D are given nothing" bash -c "[ ! -e '$ST/A.code' ] && [ ! -e '$ST/D.code' ]"
check "tasks lanes says why C takes none" bash -c "'$CCP' tasks lanes | grep -q '^lane C: lane C is running Claude Code' && '$CCP' tasks lanes | grep -qx 'lane B: free'"
check "a blocked task is not one that lacks a lane" bash -c "[ -z \"\$('$CCP' tasks waiting)\" ]"

# 3. Done is not landed: T1's commit is on lane C's branch only. C is on a turn, so it is not cut off.
commit "$CL" src/a.txt "from T1"
printf 'working %s hook\n' "$(date +%s)" >"$ST/C"; done_ C T1
check "T2 waits while T1's commits are not on main" wait_for 'why T2 | grep >/dev/null "T1 is done in lane C, but its commits are not on main yet"'
check "T3 waits for the same file, changed and not landed" wait_for 'why T3 | grep >/dev/null "lane C has changed src/a.txt"'
sleep 3
check "lane B, free all along, took neither" bash -c "[ \"\$(cat '$ST/B.code')\" = T4 ]"
printf 'idle %s hook\n' "$(date +%s)" >"$ST/C"
check "lane C, whose branch has T1's work, takes T2 once its turn ends" wait_for "runs C T2"
check "its kickoff names what it builds on" bash -c "grep -q 'It builds on T1: check that work is there' '$HOME/claude-args-C'"
check "T2 replaced C's session after its done" bash -c "cat '$S'/relay/sent/C-*-launch.txt | grep -q '^T2.md opus task [0-9a-f]* next\$'"

# 4. A squash onto main counts as landed: a task that needs T1 may then go to lane B.
"$CCP" pause B "a look" >/dev/null
f T5 '**After:** T1'; "$CCP" tasks add T5.md >/dev/null
check "a paused lane takes nothing; its reason is shown" bash -c "sleep 2; '$CCP' tasks lanes | grep -q '^lane B: paused .*a look'"
printf 'from T1\n' >"$R/src/a.txt"; G -C "$R" commit -qam "squash of T1"
"$CCP" resume B >/dev/null
check "after the squash T3 or T5 runs in lane B" wait_for "runs B T5 || runs B T3"
first="$(code B)"; done_ B "$first"
check "and then the other" wait_for "runs B T5 && grep -qs /T3.md '$HOME/claude-args-B' || { runs B T3 && grep -qs /T5.md '$HOME/claude-args-B'; }"

# 5. A lane's own queued work goes first, and a lane left half way is not built over.
f OWN; f T6; f T7 '**After:** NEVER'
"$CCP" queue B OWN.md --after-done >/dev/null; "$CCP" tasks add T6.md >/dev/null
check "add says when nothing is known of what a task needs" bash -c "'$CCP' tasks add T7.md | grep -q 'nothing named NEVER has been queued or run yet'"
done_ B "$(code B)"
check "lane B runs its own queued task, not the shared one" wait_for "runs B OWN"
check "the shared one is listed as lacking only a lane" wait_for "'$CCP' tasks waiting | grep -x >/dev/null 'T6.md task'" 300
check "status counts them" bash -c "'$CCP' status | grep -q '^tasks: shared queue for lanes B C: 2 waiting (1 ready, lacking only a lane)'"
tmux send-keys -t parallel:B -l /exit; tmux send-keys -t parallel:B Enter
check "a lane whose task never ran done is left alone" wait_for "'$CCP' tasks lanes | grep >/dev/null '^lane B: its last task OWN never ran done'"
sleep 2; check "T6 still waits" bash -c "ls '$Q'/queue/*.task | wc -l | grep -q 2"

# 6. let, cancel, a changed file.
printf 'more\n' >>"$P/T7.md"; done_ B OWN
check "T6 goes to B once OWN is said to be done" wait_for "runs B T6"
done_ B T6
check "a file changed after it was added is not run" wait_for 'why T7 | grep >/dev/null "changed after it was added"'
check "adding it again keeps its place" bash -c "'$CCP' tasks add T7.md | grep -q '^read again, place kept: T7'"
check "it still waits for what it needs" wait_for 'why T7 | grep >/dev/null "nothing named NEVER"'
"$CCP" tasks let T7 >/dev/null
check "let sends it to the next free lane all the same" wait_for "runs B T7"
f T8 '**After:** NEVER'; "$CCP" tasks add T8.md >/dev/null
check "a free lane with nothing it can start is reported, once" wait_for "[ \"\$(grep -c 'TASKS LOW: no task for free lane' '$LOG')\" -ge 1 ] && grep -q 'TASKS_LOW' '$S/relay/log/wake.log'"
check "cancel takes a task out of line" bash -c "'$CCP' tasks cancel T8 | grep -qx 'cancelled: T8' && ! ls '$Q'/queue/*.task 2>/dev/null"

# 7. A launch its lane cannot start comes back in line; a hold gives nothing out.
"$CCP" hold "a test" >/dev/null; sleep 2; f T9; "$CCP" tasks add T9.md >/dev/null; done_ B T7; sleep 3
check "under a hold nothing is given out" bash -c "ls '$Q'/queue/*.task >/dev/null 2>&1 && ! ls '$S'/relay/inbox/*.txt >/dev/null 2>&1"
id="$(basename "$(ls "$Q"/queue/*.task)")"   # as if it had been given to B just before B was paused
"$CCP" pause B >/dev/null; mv "$Q/queue/$id" "$Q/sent/$id"
n="B-20260101T000000-00-launch.txt"; printf 'T9.md opus task %s next\n' "$({ sha256sum "$P/T9.md" 2>/dev/null || shasum -a 256 "$P/T9.md"; } | cut -c1-8)" >"$S/relay/inbox/$n"
printf 'lane=B\ninbox=%s\nsent=%s\n' "$n" "$(date +%s)" >>"$Q/sent/$id"
check "a task given to a lane that was then paused goes back in line" wait_for "[ -e '$Q/queue/$id' ] && [ ! -e '$S/relay/inbox/$n' ] && grep -q 'TASK T9: back in the queue' '$LOG'"
"$CCP" release >/dev/null; "$CCP" resume B >/dev/null
check "and goes out once the lane is resumed" wait_for "runs B T9"

# 8. The merge queue: a task it could not land keeps its dependents waiting; one it landed lets them go.
f T10 '**After:** T9'; "$CCP" tasks add T10.md >/dev/null
commit "$B" src/new.txt "t9"; sha="$(git -C "$B" rev-parse HEAD)"; mkdir -p "$S/merge"
printf '%s B %s T9 conflict - rebase\n' "$(( $(date +%s) + 60 ))" "${sha:0:12}" >"$S/merge/log"; done_ B T9
check "T10 waits: T9 could not land" wait_for 'why T10 | grep >/dev/null "T9 could not land (conflict)"'
printf '%s B %s T9 landed abc rebased\n' "$(( $(date +%s) + 61 ))" "${sha:0:12}" >>"$S/merge/log"
check "T10 goes once the merge queue has landed T9" wait_for "runs B T10"

# 9. GitHub issues join the same line.
printf '[{"number": 5, "title": "Fix it", "body": "x", "user": {"login": "tjag"}, "labels": [{"name": "parallel"}]}]' >"$WORK/issues.json"
printf 'ISSUES=on\nISSUES_REPO=o/r\nISSUES_COMMENT=off\n' >>"$C"
"$CCP" issues sync
check "an issue waits in the shared queue, for the lanes that take shared tasks" bash -c "grep -qx 'lanes=B C' '$Q'/queue/*.task && grep -qx 'code=GH5' '$Q'/queue/*.task"
done_ B T10
check "a free lane takes it" wait_for "runs B GH5"
check "and the issue knows which" wait_for "'$CCP' issues sync; '$CCP' issues | grep >/dev/null '^#5 *running *B *GH5'" 20

check "it is said once per time it runs low, not on every poll" bash -c "[ \"\$(grep -c 'TASKS LOW' '$LOG')\" -le 9 ]"
"$CCP" tasks add OWN.md >/dev/null
check "a finished task may be added again" bash -c "'$CCP' tasks | grep -q '^  OWN '"
check "the relay logged no script errors" bash -c "! grep 'cc-parallel: line' '$S/relay/log/relay.err'"
check "no launch was refused" bash -c "! grep -q ' REJECT ' '$LOG'"
echo; echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
