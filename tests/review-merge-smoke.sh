#!/usr/bin/env bash
# tests/review-merge-smoke.sh: cross-lane review (REVIEW) and the merge queue (MERGE_QUEUE). A lane's `done` with
# commits ahead of main is reviewed by a headless round (a stub claude -p that writes the verdict it is told to);
# "changes" goes back to the lane, "approve" joins the queue; the queue rebases, tests and lands in order, and sends
# a conflict or a failing test back. Then REVIEW_BY=lane hands a review to another lane through the relay.
# Needs tmux and git. Run from the repo root: bash tests/review-merge-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-rm.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccprm.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$WORK/bin" "$WORK/stub"
unset TMUX
export GIT_ALLOW_PROTOCOL=file; cd "$WORK" || exit 1   # it pushes: only ever to local paths, never from your clone
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-80}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
finish() { tmux kill-server 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT
G() { git -c user.email=t@example.com -c user.name=t "$@"; }

# A stub claude. Headless (-p): records its arguments, reads the prompt on stdin and writes the file it names with the
# verdict in $HOME/verdict (approve unless it says otherwise). As the real one, it writes a file only when an Edit(path)
# rule allows it: Claude Code never matches a Write(path) rule. Interactive: echoes the lines it is sent; /exit ends it.
cp "$(command -v bash)" "$WORK/stub/claude"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$WORK/stub/claude" "$WORK/stub/claude.sh" >"$WORK/bin/claude"; chmod +x "$WORK/bin/claude"
cat >"$WORK/stub/claude.sh" <<'EOF'
case " $* " in *" -p "*)
  printf '%s\n' "$@" >"$HOME/review-args"; p="$(cat)"
  out="$(printf '%s\n' "$p" | sed -n 's/.*Write \([^ ]*\) and nothing else.*/\1/p' | head -n 1)"
  case "$*" in *"Edit(/$out)"*) ;; *) echo "Permission to use Write has been denied"; exit 0 ;; esac
  v=approve; [ -f "$HOME/verdict" ] && v="$(cat "$HOME/verdict")"
  [ "$v" = none ] && { echo "no verdict today" >"$out"; exit 0; }
  printf 'VERDICT: %s\n\n1. stub.txt:1 says hello; say goodbye instead.\n' "$v" >"$out"; exit 0 ;;
esac
printf '%s\n' "$@" >"$HOME/claude-args-$CC_PARALLEL_LANE"
while IFS= read -r line; do printf '%s\n' "$line" >>"$HOME/claude-input-$CC_PARALLEL_LANE"; [ "$line" = /exit ] && exit 0; done
EOF
export PATH="$WORK/bin:$PATH"

R="$WORK/repo"; git init -q -b main "$R"
printf '#!/bin/sh\n! grep -rqs BROKEN --include=*.txt .\n' >"$R/check.sh"; printf 'one\ntwo\nthree\n' >"$R/shared.txt"
G -C "$R" add -A && G -C "$R" commit -q -m init
"$CCP" init --repo "$R" --lanes 3 >/dev/null
C="$XDG_CONFIG_HOME/cc-parallel/config"
printf 'POLL=1\nCLAUDE_BIN=%q\nREVIEW=on\nMERGE_QUEUE=on\nMERGE_TEST="sh check.sh"\nMODEL_FLOOR=opus\nREVIEW_RETRIES=0\n' "$WORK/bin/claude" >>"$C"
S="$XDG_STATE_HOME/cc-parallel"; ST="$S/status"; LOG="$S/relay/log/relay.log"; mkdir -p "$ST"
B="$R-lanes/b"; CL="$R-lanes/c"
task() { printf '%s %s opus task -\n' "$(date +%s)" "$2" >"$ST/$1.sprint"; printf '%s.md\n' "$2" >"$ST/$1.file"; printf '# %s · a task\n' "$2" >"$HOME/Downloads/$2.md"; }   # LANE CODE: as launch records it
commit() { printf '%s\n' "$3" >"$1/$2" && G -C "$1" add -A && G -C "$1" commit -q -m "$2: $3"; }   # DIR FILE TEXT
done_() { sleep 1; "$CCP" "done" "$2" --lane "$1" >/dev/null; }   # a second apart: done times are whole seconds
tick() { "$CCP" land-tick; }
state() { cut -d' ' -f1 "$S/reviews/$1-$(G -C "$2" rev-parse --short=12 HEAD)/state" 2>/dev/null; }   # LANE DIR
on_main() { G -C "$R" show "main:$1" 2>/dev/null | grep -qx "$2"; }

# 1. Before the feature saw a done, nothing is reviewed: an old done stays old.
tick; check "the first tick only notes when review started" test -f "$S/reviews/.since"

# 2. Approve: lane B's work is reviewed by a round, approved, queued, tested and lands on main.
task B T1; commit "$B" b.txt "from b"; done_ B T1; tick
check "a done with commits ahead of main is queued for review" grep -q "REVIEW B: T1 .* queued (round 1, 1 commit(s), by round)" "$LOG"
check "the review gate holds lane B meanwhile" grep -q '^review B-' "$ST/B.gate"
check "the round runs and approves" wait_for '[ "$(state B "$B")" = approve ]'
check "the round runs opus, may write only its verdict" bash -c "grep -qx opus '$HOME/review-args' && grep -q 'Edit(//.*/verdict.md)' '$HOME/review-args'"
check "the round gets the secret file rules" grep -q '"deny":\[.*"Read(~/.aws/\*\*)"' "$HOME/review-args"
check "it may read the lane's commits, also as git -C" grep -q "Bash(git -C $B show \*)" "$HOME/review-args"
check "the prompt names the task file" grep -q "Downloads/T1.md (read it whole first)" "$S/reviews/B-$(G -C "$B" rev-parse --short=12 HEAD)/prompt.txt"
check "an approved branch joins the merge queue" grep -q " B $(G -C "$B" rev-parse HEAD) T1 B-" "$S/merge/queue"
check "the gate now waits for the landing" grep -q '^merge ' "$ST/B.gate"
tick; check "the queue lands it on main (checked out in lane A, clean, not working)" wait_for 'on_main b.txt "from b"'
check "the landing is logged as tested" wait_for 'grep -q "MERGE B: T1 .* landed: on main, tests passed" "$LOG"'
check "the gate is released once it landed" wait_for '[ ! -f "$ST/B.gate" ]'
check "the queue is empty" wait_for "[ ! -s '$S/merge/queue' ]"   # the entry goes last: a runner killed before that is done again

# 3. Changes: lane C's review asks for changes, which go back to C; its fix is reviewed again (round 2) and lands,
# rebased onto the main that now has B's work.
echo changes >"$HOME/verdict"
task C T2; commit "$CL" c.txt "from c"; done_ C T2; tick
check "the review asks for changes" wait_for '[ "$(state C "$CL")" = changes ]'
check "the verdict goes back to lane C as a relay" wait_for 'ls "$S/relay/inbox"/C-*-relay.txt >/dev/null 2>&1'
check "... naming the review file" grep -q '^T2_REVIEW_1.md ' "$S"/relay/inbox/C-*-relay.txt
check "the review file holds the findings and says to run done again" bash -c "grep -q 'stub.txt:1' '$HOME/Downloads/T2_REVIEW_1.md' && grep -q 'done T2' '$HOME/Downloads/T2_REVIEW_1.md'"
check "status shows the gate on lane C" bash -c "'$CCP' review | grep -q 'gate: lane C.s review asked for changes'"
check "nothing of C's is queued to land" bash -c "! grep -q ' C ' '$S/merge/queue'"
rm -f "$S"/relay/inbox/C-*-relay.txt
echo approve >"$HOME/verdict"; commit "$CL" c.txt "from c, fixed"; done_ C T2; tick
check "the fix is reviewed again, as round 2" wait_for 'grep -q "REVIEW C: T2 .* approve (round 2" "$LOG"'
tick; check "C lands, rebased onto B's landing" wait_for 'on_main c.txt "from c, fixed" && on_main b.txt "from b"'
# The branch moves before the relay logs the landing, so on a slow machine the line can come a moment later.
check "... and says it was rebased" wait_for 'grep -q "MERGE C: T2 .* landed: on main, rebased, tests passed" "$LOG"'

# 4. A conflict: lane B changes shared.txt line 2 on its old base while C's landing changed it too. The queue does not
# land it and sends it back to B.
commit "$CL" shared.txt "$(printf 'one\nTWO by c\nthree')"; task C T3; done_ C T3; tick; wait_for '[ "$(state C "$CL")" = approve ]'; tick
wait_for 'on_main shared.txt "TWO by c"'
task B T4; commit "$B" shared.txt "$(printf 'one\nTWO by b\nthree')"; done_ B T4; tick
wait_for '[ "$(state B "$B")" = approve ]'; tick
check "a rebase conflict does not land" wait_for 'grep -q "MERGE B: T4 .* conflict: rebase onto main conflicts in shared.txt" "$LOG"'
check "main keeps C's line" on_main shared.txt "TWO by c"
check "the conflict goes back to lane B" wait_for 'ls "$S/relay/inbox"/B-*-relay.txt >/dev/null 2>&1 && grep -q "^T4_MERGE_" "$S"/relay/inbox/B-*-relay.txt'
check "the merge worktree is left clean (no rebase in progress)" bash -c "[ -z \"\$(git -C '$S/merge/work' status --porcelain)\" ] && [ ! -d \"\$(git -C '$S/merge/work' rev-parse --git-dir)/rebase-merge\" ]"
rm -f "$S"/relay/inbox/B-*-relay.txt

# 5. A failing MERGE_TEST does not land.
G -C "$B" reset -q --hard main; task B T5; commit "$B" bad.txt BROKEN; done_ B T5; tick
wait_for '[ "$(state B "$B")" = approve ]'; tick
check "a branch whose MERGE_TEST fails does not land" wait_for 'grep -q "MERGE B: T5 .* failed: MERGE_TEST failed" "$LOG"'
check "main has no bad.txt" bash -c "! git -C '$R' cat-file -e main:bad.txt 2>/dev/null"

# 6. Nothing ahead: a done with no commits is noted, not reviewed. A verdict with no VERDICT line is an error.
G -C "$B" reset -q --hard main; task B T6; done_ B T6; tick
check "a done with no commits ahead is not reviewed" grep -q "REVIEW B: T6 is done with no commits ahead of main" "$LOG"
echo none >"$HOME/verdict"; task B T7; commit "$B" b7.txt seven; done_ B T7; tick
check "a reply with no VERDICT line is an error, and the gate opens" wait_for '[ "$(state B "$B")" = error ] && [ ! -f "$ST/B.gate" ]'
check "status shows review and the merge queue" bash -c "'$CCP' status | grep -q '^review: on (by round, opus)' && '$CCP' status | grep -q '^merge queue: on, to main (local, tested)'"
check "doctor checks them" bash -c "'$CCP' doctor | grep -q 'ok    the merge queue lands on main, checked out in'"
check "the error points at what the reviewer said" grep -q "REVIEW B: T7 .* error .*no VERDICT line in " "$LOG"
check "one failed review is not yet a pattern" bash -c "! '$CCP' status | grep -q 'all FAILED'"
cp "$S/reviews/log" "$WORK/reviews.log"; for _ in 1 2; do tail -n 1 "$WORK/reviews.log" >>"$S/reviews/log"; done
check "three failed reviews in a row show in status" bash -c "'$CCP' status | grep -q '^review: .*the last 3 all FAILED'"
check "... and fail doctor" bash -c "'$CCP' doctor | grep -q 'FAIL.*the last 3 reviews all failed'"
cp "$WORK/reviews.log" "$S/reviews/log"
echo approve >"$HOME/verdict"

# 7. By hand: review a lane now, add it to the queue, take it off again.
G -C "$B" reset -q --hard main; commit "$B" b8.txt eight
check "review LANE runs a round now" bash -c "'$CCP' review B | grep -q ': approve · '"
check "merge add queues it" bash -c "'$CCP' merge add B | grep -q 'queued lane B'"
check "merge lists it" bash -c "'$CCP' merge | grep -q '1. lane B'"
check "merge remove takes it off" bash -c "'$CCP' merge remove B | grep -q 'taken off' && [ ! -s '$S/merge/queue' ]"

# 7b. MERGE_LAND=push: the queue pushes to the remote's main (never forced) and keeps local main in step.
git clone -q --bare "$R" "$WORK/origin.git"; G -C "$R" remote add origin "$WORK/origin.git"; G -C "$R" fetch -q origin
printf 'MERGE_LAND=push\n' >>"$C"
G -C "$B" reset -q --hard main; task B T8; commit "$B" b8p.txt pushed; done_ B T8; tick
wait_for '[ "$(state B "$B")" = approve ]'; tick
check "with MERGE_LAND=push it lands on the remote's main" wait_for 'git -C "$WORK/origin.git" show main:b8p.txt 2>/dev/null | grep -qx pushed'
printf 'MERGE_LAND=local\n' >>"$C"

# 7c. Lanes that push to the remote's main themselves, with a local main nobody updates: a review covers the commits the
# lane made for its task, and nothing the other lanes landed before, between or after them.
printf 'MERGE_QUEUE=off\n' >>"$C"; echo approve >"$HOME/verdict"
P() { G -C "$1" fetch -q origin && G -C "$1" rebase -q origin/main && G -C "$1" push -q origin HEAD:main; }   # DIR: land by hand
rv() { echo "$S/reviews/$1-$(G -C "$2" rev-parse --short=12 HEAD)"; }   # LANE DIR
G -C "$B" fetch -q origin; G -C "$B" reset -q --hard origin/main; G -C "$CL" reset -q --hard origin/main
task C O1; commit "$CL" old.txt "other work, earlier"; P "$CL"
sleep 1; task B S1; commit "$B" s1a.txt "mine, first"; P "$B"
commit "$CL" mid.txt "other work, between"; P "$CL"
commit "$B" s1b.txt "mine, second"; G -C "$B" commit -q --amend -m "s1b.txt: amended"; P "$B"
done_ B S1; tick; V="$(rv B "$B")"
check "work the lane already pushed is still reviewed" wait_for '[ "$(state B "$B")" = approve ]'
check "... as its own 2 commits" grep -q "REVIEW B: S1 .* queued (round 1, 2 commit(s), by round)" "$LOG"
check "the diff holds both of them" bash -c "grep -q '^+mine, first' '$V/diff.patch' && grep -q '^+mine, second' '$V/diff.patch'"
check "... and nothing other lanes landed" bash -c "! grep -q 'other work' '$V/diff.patch' && ! grep -q 'mid.txt\|old.txt' '$V/log.txt'"
sleep 1; task B S2; G -C "$B" pull -q --ff-only origin main; commit "$B" s2a.txt "next, one"; commit "$B" s2b.txt "next, two"; P "$B"
done_ B S2; tick; V="$(rv B "$B")"; wait_for '[ "$(state B "$B")" = approve ]'
check "the next task's review leaves out the last task's commits" bash -c "grep -q '^+next, one' '$V/diff.patch' && grep -q '^+next, two' '$V/diff.patch' && ! grep -q 'mine,' '$V/diff.patch'"
commit "$CL" late.txt "other work, late"; P "$CL"; sleep 1; task B S3; G -C "$B" pull -q --ff-only origin main; done_ B S3; tick
check "a task that only pulled others' work has nothing to review" grep -q "REVIEW B: S3 is done with no commits ahead of" "$LOG"

# 7d. A lane's done may name another code than its launch recorded (a task file with no code in its title is "Sprint"):
# it is still that task. Its pushed work is reviewed, against its task file, and "changes" go back to the lane.
sleep 1; task B Sprint; commit "$B" q1.txt "named otherwise"; P "$B"; echo changes >"$HOME/verdict"; rm -f "$S"/relay/inbox/B-*-relay.txt
done_ B Q77; tick; V="$(rv B "$B")"
check "a done under another code than the launch's is reviewed" wait_for '[ "$(state B "$B")" = changes ]'
check "... as the lane's own commit" bash -c "grep -q '^+named otherwise' '$V/diff.patch' && ! grep -q 'other work' '$V/diff.patch'"
check "... with its task file" grep -q "Downloads/Sprint.md (read it whole first)" "$V/prompt.txt"
check "... and its findings go back to the lane" wait_for 'grep -q "^Q77_REVIEW_1.md " "$S"/relay/inbox/B-*-relay.txt 2>/dev/null'
rm -f "$S"/relay/inbox/B-*-relay.txt "$ST/B.gate"

# 7e. Tasks one after another under the same code: rounds and findings files are each task's own; a failed review is no round.
sleep 1; task B Q77; echo none >"$HOME/verdict"; commit "$B" q2.txt "same code"; P "$B"; done_ B Q77; tick
wait_for '[ "$(state B "$B")" = error ]'; echo changes >"$HOME/verdict"; commit "$B" q3.txt "same code, more"; P "$B"; done_ B Q77; tick; V="$(rv B "$B")"
check "a new task of the same code starts at round 1, a failed review not counted" wait_for '[ "$(state B "$B")" = changes ] && grep -qx round=1 "$V/info"'
check "its findings do not overwrite the earlier task's" wait_for 'grep -q "^Q77_B_.*_REVIEW_1.md " "$S"/relay/inbox/B-*-relay.txt 2>/dev/null'
rm -f "$S"/relay/inbox/B-*-relay.txt; commit "$B" q4.txt "same code, fixed"; P "$B"; done_ B Q77; tick; V="$(rv B "$B")"
check "its next review is round 2" wait_for 'grep -qx round=2 "$V/info"'; wait_for '[ "$(state B "$B")" = changes ]'
rm -f "$S"/relay/inbox/B-*-relay.txt "$ST/B.gate"; echo approve >"$HOME/verdict"

# 8. REVIEW_BY=lane, through the relay: lane B's work goes to a free lane (C) as a read-only review task; the verdict
# file it writes comes back, and a launch queued for B --after-done waits for it.
printf 'REVIEW_BY=lane\nMERGE_QUEUE=off\nREVIEW_LANES="C"\n' >>"$C"
rm -f "$S"/relay/inbox/*.txt; for l in B C; do [ -f "$ST/$l.done" ] && mv "$ST/$l.done" "$ST/$l.done.prev"; done   # as a launch leaves them
"$CCP" up >/dev/null; wait_for "[ -f '$S/relay/log/heartbeat' ]"
G -C "$B" reset -q --hard main; task B T9; commit "$B" b9.txt nine
printf '# T10 · next\n' >"$HOME/Downloads/T10.md"; "$CCP" queue B T10.md opus task --after-done >/dev/null
done_ B T9
check "the review goes to lane C" wait_for 'grep -q "REVIEW B: T9 goes to lane C" "$LOG"'
id="B-$(G -C "$B" rev-parse --short=12 HEAD)"
check "lane C is launched on it, read-only" wait_for "grep -qs 'REVIEW-$id · lane C · read-only' '$HOME/claude-args-C'"
check "B's next launch waits for the review" wait_for 'grep -q "HOLD B-.*is in review" "$LOG"'
printf 'VERDICT: approve\n' >"$HOME/Downloads/REVIEW-${id}_VERDICT.md"
check "the lane's verdict is collected" wait_for 'grep -q "REVIEW B: T9 .* approve (round 1, by lane C)" "$LOG"'
check "then B's next launch starts" wait_for "[ -f '$HOME/claude-args-B' ]"

echo; echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
