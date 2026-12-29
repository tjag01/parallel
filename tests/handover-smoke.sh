#!/usr/bin/env bash
# tests/handover-smoke.sh: HANDOVER=on. A lane commits and runs done; its own push fails; the relay has the work reviewed
# and only an approval pushes it to the remote's main. Work that was refused, or that no review could read, stays
# unpushed and is in the lane's next review. And a review that could not run is tried once more (REVIEW_RETRIES).
# Needs git. Run from the repo root: bash tests/handover-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-ho.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
# This test pushes. Three things keep every push in $WORK: git may use no transport but local paths, nothing runs from
# the directory it was started in (your real clone), and the stub lane pushes only from a lane of this test's own.
export GIT_ALLOW_PROTOCOL=file CCP_TEST_WORK="$WORK"
unset GIT_DIR GIT_WORK_TREE CC_PARALLEL_LANE CC_PARALLEL_CONF CC_PARALLEL_STATUS
cd "$WORK" || exit 1
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpho.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$WORK/bin"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
finish() { tmux kill-server 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT
G() { git -c user.email=t@example.com -c user.name=t "$@"; }

# A stub claude. Headless: writes the verdict in $HOME/verdict ("none": no VERDICT line; "once": none the first time,
# then approve). Interactive (a lane): keeps its kickoff, and does what an agent with a pushing habit would.
cat >"$WORK/bin/claude" <<'EOF'
#!/usr/bin/env bash
case " $* " in *" -p "*)
  p="$(cat)"; echo run >>"$HOME/rounds"
  out="$(printf '%s\n' "$p" | sed -n 's/.*Write \([^ ]*\) and nothing else.*/\1/p' | head -n 1)"
  v="$(cat "$HOME/verdict")"; [ "$v" = once ] && { v=none; echo approve >"$HOME/verdict"; }
  [ -f "$HOME/slow" ] && { : >"$HOME/slow-started"; while [ -f "$HOME/slow" ]; do sleep 0.1; done; }
  [ "$v" = none ] && { echo "no verdict today"; exit 0; }
  printf 'VERDICT: %s\n\n1. x.txt:1 say goodbye instead.\n' "$v" >"$out"; exit 0 ;;
esac
# Not a lane of this test (doctor asks for --version, say): do nothing.
[ -n "${CC_PARALLEL_LANE:-}" ] && [ -n "${CCP_TEST_WORK:-}" ] || exit 0
case "$(pwd -P)/" in "$CCP_TEST_WORK"/repo*/*|"$CCP_TEST_WORK"/repo/*) ;; *) exit 0 ;; esac
[ "$(git config remote.origin.url)" = "$CCP_TEST_WORK/origin.git" ] || exit 0
printf '%s\n' "$@" >"$HOME/kickoff-$CC_PARALLEL_LANE"
{ git push origin HEAD:main; echo "rc=$?"; git push "$(git config remote.origin.url)" HEAD:main; echo "rc=$?"; } >"$HOME/push-$CC_PARALLEL_LANE" 2>&1
{ git fetch origin && echo fetched; git push "$HOME/other.git" HEAD:main && echo other-pushed; } >"$HOME/fetch-$CC_PARALLEL_LANE" 2>&1
"$CC_PARALLEL_BIN" merge add "$CC_PARALLEL_LANE" >"$HOME/add-$CC_PARALLEL_LANE" 2>&1
exit 0
EOF
chmod +x "$WORK/bin/claude"; export PATH="$WORK/bin:$PATH"

R="$WORK/repo"; O="$WORK/origin.git"; git init -q -b main "$R"
printf '#!/bin/sh\n! grep -rqs BROKEN --include=*.txt .\n' >"$R/check.sh"; G -C "$R" add -A; G -C "$R" commit -q -m init
git clone -q --bare "$R" "$O"; git init -q --bare "$HOME/other.git"
G -C "$R" remote add origin "$O"; G -C "$R" fetch -q origin
"$CCP" init --repo "$R" --lanes 3 >/dev/null
C="$XDG_CONFIG_HOME/cc-parallel/config"
printf 'CLAUDE_BIN=%q\nHANDOVER=on\nMERGE_TEST="sh check.sh"\nREVIEW_RETRY_WAIT=2\n' "$WORK/bin/claude" >>"$C"
S="$XDG_STATE_HOME/cc-parallel"; ST="$S/status"; LOG="$S/relay/log/relay.log"; mkdir -p "$ST"
A="$R"; B="$R-lanes/b"; CL="$R-lanes/c"
task() { printf '%s %s opus task -\n' "$(date +%s)" "$2" >"$ST/$1.sprint"; printf '%s.md\n' "$2" >"$ST/$1.file"; printf '# %s · a task\n' "$2" >"$HOME/Downloads/$2.md"; }   # LANE CODE: as launch records it
commit() { printf '%s\n' "$3" >"$1/$2" && G -C "$1" add -A && G -C "$1" commit -q -m "$2: $3"; }   # DIR FILE TEXT
done_() { sleep 1; "$CCP" "done" "$2" --lane "$1" >/dev/null; }   # a second apart: done times are whole seconds
tick() { "$CCP" land-tick; }
until_() { for _ in $(seq 1 80); do tick; eval "$1" && return 0; sleep 0.25; done; return 1; }   # polling as the relay does
rv() { echo "$S/reviews/$1-$(G -C "$2" rev-parse --short=12 HEAD)"; }   # LANE DIR
state() { cut -d' ' -f1 "$(rv "$1" "$2")/state" 2>/dev/null; }
pushed() { git -C "$O" show "main:$1" 2>/dev/null | grep -x "$2" >/dev/null; }   # FILE LINE, on the remote's main
absent() { ! git -C "$O" cat-file -e "main:$1" 2>/dev/null; }
has() { grep -q -- "$@"; }
hasnt() { ! grep -q -- "$@"; }
echo approve >"$HOME/verdict"; tick

# 1. The lane's session: told to hand over, its pushes fail, everything else git does still works.
printf '# T1 · a task\n' >"$HOME/Downloads/T1.md"; commit "$B" b1.txt one
"$CCP" launch B T1.md opus task >/dev/null 2>&1
check "the kickoff says to hand over, not push" has 'Hand your work over instead of pushing it.*done T1' "$HOME/kickoff-B"
check "the lane's push to origin fails, by name and by URL" test "$(grep -c 'rc=128' "$HOME/push-B")" = 2
check "... and the error says what to do instead" has 'commit-and-run-cc-parallel-done' "$HOME/push-B"
check "nothing reached origin" absent b1.txt
check "it can still fetch" has '^fetched' "$HOME/fetch-B"
check "... and push to other repositories" has other-pushed "$HOME/fetch-B"
check "it cannot queue its own work unreviewed" has 'not from a lane' "$HOME/add-B"
check "the repository's own git config is untouched" hasnt cc-parallel "$R/.git/config"

# 2. Approved: pushed. HANDOVER alone turned the review, the queue and its push on.
done_ B T1; tick
check "nothing is pushed before the review" absent b1.txt
check "an approval pushes it to origin's main" until_ 'pushed b1.txt one'
check "the reviewer is told that an approval pushes it" has 'your approval pushes every commit' "$(rv B "$B")/prompt.txt"
"$CCP" status >"$WORK/status" 2>&1; check "status says so" has '^hand-over: on.*origin/main' "$WORK/status"
"$CCP" doctor >"$WORK/doctor" 2>&1; check "doctor says so" has 'ok    hand-over: lanes push nothing' "$WORK/doctor"

# 3. Changes: not pushed; the note tells the lane not to push; the fix lands.
echo changes >"$HOME/verdict"; task B T2; commit "$B" b2.txt bad; done_ B T2
check "changes are asked for" until_ '[ "$(state B "$B")" = changes ]'
tick; check "refused work is not pushed" absent b2.txt
check "the note says do not push, run done again" until_ 'has "(do not push), then run .* done T2" "$HOME/Downloads/T2_REVIEW_1.md"'
echo approve >"$HOME/verdict"; commit "$B" b2.txt good; done_ B T2
check "the fix is approved and pushed" until_ 'pushed b2.txt good'

# 4. Another lane, behind: rebased, then pushed; then a task with no commits of its own has nothing to land.
task C T3; commit "$CL" c3.txt three; done_ C T3
check "a lane that is behind is rebased and pushed" until_ 'pushed c3.txt three && pushed b2.txt good'
until_ '[ ! -f "$ST/C.gate" ]'; task C T4; done_ C T4; tick
check "its landed commits are not reviewed again" has "REVIEW C: T4 is done with no commits ahead" "$LOG"

# 5. No verdict once: tried again, then pushed.
: >"$HOME/rounds"; echo once >"$HOME/verdict"; task B T5; commit "$B" b5.txt five; done_ B T5
check "a review with no verdict is set to run again" until_ 'has "REVIEW B: T5 could not be reviewed: .*trying again in 2s (retry 1 of 1)" "$LOG"'
check "... and the lane's gate still waits for it" test -f "$ST/B.gate"
check "the second try approves, and it is pushed" until_ 'pushed b5.txt five'
check "that took two rounds" test "$(grep -c . "$HOME/rounds")" = 2
check "the first round's log is kept" has 'no verdict today' "$(rv B "$B")/round.log.1"
check "the first try is not counted as a review" hasnt ' T5 error ' "$S/reviews/log"

# 6. No verdict twice: stays unpushed, the lane goes on, and its next review covers that work too.
: >"$HOME/rounds"; echo none >"$HOME/verdict"; task B T6; commit "$B" b6.txt six; done_ B T6
check "twice without a verdict is an error" until_ '[ "$(state B "$B")" = error ]'
check "... after two rounds, no more" test "$(grep -c . "$HOME/rounds")" = 2
check "the lane's gate opens" until_ '[ ! -f "$ST/B.gate" ]'
check "the log says it was not pushed" has "HANDOVER B: T6 .* was not pushed: nobody reviewed it" "$LOG"
tick; check "unreviewed work is not pushed" absent b6.txt
check "... or queued" test ! -s "$S/merge/queue"
echo changes >"$HOME/verdict"; task B T7; commit "$B" b7.txt seven; done_ B T7
until_ '[ "$(state B "$B")" = changes ]'
check "the next review holds that task's commits" has "^+six" "$(rv B "$B")/diff.patch"
check "... with the new one's" has "^+seven" "$(rv B "$B")/diff.patch"
tick; check "refused, neither is pushed" eval 'absent b6.txt && absent b7.txt'

# 7. By hand: a review that errored can be run again.
echo none >"$HOME/verdict"; commit "$B" b7.txt "seven, fixed"; done_ B T7; until_ '[ "$(state B "$B")" = error ]'
echo approve >"$HOME/verdict"; "$CCP" review B >"$WORK/again" 2>&1
check "review LANE runs a failed review again" has ': approve · ' "$WORK/again"
check "and its approval pushes everything" until_ 'pushed b6.txt six && pushed b7.txt "seven, fixed"'

# 8. Handed over twice: the older one, still in review, does not land.
G -C "$CL" fetch -q origin; G -C "$CL" reset -q --hard origin/main; : >"$HOME/slow"
task C T8; commit "$CL" c8.txt "first try"; done_ C T8; until_ '[ -f "$HOME/slow-started" ]'
G -C "$CL" reset -q --hard HEAD^; commit "$CL" c8.txt "second try"; done_ C T8; tick; rm -f "$HOME/slow"
check "the newer hand-over lands" until_ 'pushed c8.txt "second try"'
check "the older one's verdict is set aside" has 'T8 .* was handed over again meanwhile' "$LOG"
git -C "$O" log --format=%s main >"$WORK/landed"; check "... and it never landed" hasnt 'first try' "$WORK/landed"

# 8b. The same when the second done names the task differently: still this launch's task.
G -C "$CL" fetch -q origin; G -C "$CL" reset -q --hard origin/main; rm -f "$HOME/slow-started"; : >"$HOME/slow"
task C T8b; commit "$CL" c8b.txt "early try"; done_ C T8b; until_ '[ -f "$HOME/slow-started" ]'
G -C "$CL" reset -q --hard HEAD^; commit "$CL" c8b.txt "late try"; done_ C Sprint-T8b; tick; rm -f "$HOME/slow"
check "a second hand-over under another code lands" until_ 'pushed c8b.txt "late try"'
git -C "$O" log --format=%s main >"$WORK/landed"; check "... instead of the first" hasnt 'early try' "$WORK/landed"

# 9. A lane working on main itself (the main checkout) hands over too, and a failing test pushes nothing.
G -C "$A" fetch -q origin; G -C "$A" reset -q --hard origin/main
task A T9; commit "$A" a9.txt nine; done_ A T9
check "commits on the local main are handed over too" until_ 'pushed a9.txt nine'
G -C "$B" fetch -q origin; G -C "$B" reset -q --hard origin/main; task B T10; commit "$B" bad.txt BROKEN; done_ B T10
check "approved work that fails MERGE_TEST is sent back" until_ 'has "SEND-BACK B: T10_MERGE_" "$LOG"'
check "... not pushed" absent bad.txt
check "... with the remote's main to rebase on, and no push" eval 'has "git rebase origin/main" "$HOME"/Downloads/T10_MERGE_*.md && has "^not push" "$HOME"/Downloads/T10_MERGE_*.md'

# 10. A lane that pushed all the same (started before HANDOVER, say) is reviewed after the fact, and the log says so.
G -C "$CL" fetch -q origin; G -C "$CL" reset -q --hard origin/main; sleep 1; task C T11; commit "$CL" c11.txt eleven
G -C "$CL" push -q origin HEAD:main; done_ C T11; tick
check "a lane's own push is noticed" has "HANDOVER C: T11 is on origin/main already" "$LOG"
check "... and still reviewed" until_ '[ "$(state C "$CL")" = approve ]'

# 11. Off, nothing changes for a lane.
printf 'HANDOVER=off\n' >>"$C"; "$CCP" launch C T11.md opus task >/dev/null 2>&1
check "with HANDOVER off a lane is not told to hand over" hasnt 'Hand your work over' "$HOME/kickoff-C"
check "... and its push works" has 'rc=0' "$HOME/push-C"

# 12. The test itself: the stub lane does nothing outside this test's lanes.
git init -q -b main "$WORK/real"; git init -q --bare "$WORK/real.git"; G -C "$WORK/real" commit -q --allow-empty -m real
G -C "$WORK/real" remote add origin "$WORK/real.git"
(cd "$WORK/real" && claude --version; CC_PARALLEL_LANE="" claude x; CC_PARALLEL_LANE=B claude x) >/dev/null 2>&1
check "the stub lane never pushes from another repository" test -z "$(git -C "$WORK/real.git" for-each-ref)"

echo; echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
