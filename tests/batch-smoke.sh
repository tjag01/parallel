#!/usr/bin/env bash
# tests/batch-smoke.sh: batch landing (MERGE_BATCH). Several waiting branches are stacked, tested once and landed
# together; a batch that fails is split until the branch that breaks it is found, which goes back to its lane while the
# others land. The queue is run in the foreground (merge run), so no tmux and no relay. Counts every MERGE_TEST run.
# Run from the repo root: bash tests/batch-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-ba.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state" WORK
export GIT_ALLOW_PROTOCOL=file   # git reaches only repositories on this disk
cd "$WORK" || exit 1
mkdir -p "$HOME/Downloads"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if ("$@"); then ok "$d"; else no "$d"; fi; }
G() { git -c user.email=t@example.com -c user.name=t "$@"; }

# MERGE_TEST: notes each run, runs $WORK/during once if there is one, and fails on a file that says BROKEN.
cat >"$WORK/test.sh" <<'EOS'
echo run >>"$WORK/runs"
if [ -f "$WORK/during" ]; then mv "$WORK/during" "$WORK/during.ran"; sh "$WORK/during.ran"; fi
if grep -rqs BROKEN --include=*.txt .; then echo "a file says BROKEN"; exit 1; fi
EOS

R="$WORK/repo"; git init -q -b main "$R"
printf 'one\ntwo\nthree\n' >"$R/shared.txt"; printf '1.4.9\n' >"$R/VERSION"; printf '# Changelog\n' >"$R/CHANGELOG.md"
G -C "$R" add -A && G -C "$R" commit -q -m init
"$CCP" init --repo "$R" --lanes 5 >/dev/null
C="$XDG_CONFIG_HOME/cc-parallel/config"
printf 'CLAUDE_BIN=true\nMERGE_QUEUE=on\nMERGE_BATCH=8\nMERGE_TEST="sh %s/test.sh"\nHOLD_FILE=%s/hold\n' "$WORK" "$WORK" >>"$C"; echo FREE >"$WORK/hold"
S="$XDG_STATE_HOME/cc-parallel"; ST="$S/status"; LOG="$S/relay/log/relay.log"; P="$HOME/Downloads"; mkdir -p "$ST" "$S/relay/inbox"
dir() { printf '%s-lanes/%s' "$R" "$(tr '[:upper:]' '[:lower:]' <<<"$1")"; }   # LANE
work() { # LANE CODE FILE TEXT: the lane, on task CODE, commits FILE on top of the main it last saw, and queues it
  local d; d="$(dir "$1")"
  printf '%s %s opus task -\n' "$(date +%s)" "$2" >"$ST/$1.sprint"; printf '%s.md\n' "$2" >"$ST/$1.file"; printf '# %s\n' "$2" >"$P/$2.md"
  G -C "$d" reset -q --hard "${BASE:-main}"; printf '%s\n' "$4" >"$d/$3"; G -C "$d" add -A; G -C "$d" commit -q -m "$2: $3"
  "$CCP" merge add "$1" >/dev/null
}
run() { : >"$WORK/runs"; "$CCP" merge run; }
runs() { [ "$(grep -c '' "$WORK/runs")" = "$1" ]; }
has() { G -C "$R" show "main:$1" 2>/dev/null | grep -x "$2" >/dev/null; }
hasnt() { ! G -C "$R" cat-file -e "main:$1" 2>/dev/null; }
said() { grep -q "$1" "$LOG"; }
back() { ls "$S/relay/inbox/$1"-*-relay.txt >/dev/null 2>&1; }   # LANE: something was sent back to it
empty() { [ ! -s "$S/merge/queue" ]; }

# 1. All pass: one test for three branches, landed in the order they finished, each with its own line in the log.
work B T1 b.txt b; work C T2 c.txt c; work D T3 d.txt d; run
check "three branches land" eval 'has b.txt b && has c.txt c && has d.txt d && empty'
check "... after one test run" runs 1
check "... in the order they finished" test "$(G -C "$R" log --format=%s -3 main | tr '\n' ' ')" = "T3: d.txt T2: c.txt T1: b.txt "
check "each has its own landed line, naming the batch" test "$(grep -c ' landed .*tests passed, in a batch of 3 (T1, T2, T3)$' "$S/merge/log")" = 3
check "each landed line has the commit that lane's work landed as" eval 'for x in T1 T2 T3; do n="$(awk -v c="$x" "\$4 == c { print \$6 }" "$S/merge/log")"; G -C "$R" log -1 --format=%s "$n" | grep -q "^$x:" || exit 1; done'
check "every gate is open" eval '! ls "$ST"/*.gate 2>/dev/null'
check "a branch's log points at the batch's" eval 'grep -q "landed as part of a batch; its log is .*-D-" "$S"/merge/runs/*-B-*.log'

# 2. One of four fails: it goes back to its lane and the other three land.
work B T4 b2.txt b; work C T5 bad.txt BROKEN; work D T6 d2.txt d; work E T7 e2.txt e; run
check "the good ones land" eval 'has b2.txt b && has d2.txt d && has e2.txt e'
check "the failing one does not" hasnt bad.txt
check "... and is off the queue" empty
check "... and goes back to its own lane, nobody else's" eval 'back C && ! back B && ! back D && ! back E'
check "... with the failing test's output" eval 'grep -q "a file says BROKEN" "$P"/T5_MERGE_*.md'
check "... and what it was tested on top of" said "MERGE C: T5 .* failed: MERGE_TEST failed (rc=1) on top of T4, which landed"
check "four tests in all (4 together, 2, 1, then the last 2 together)" runs 4
rm -f "$S"/relay/inbox/*

# 3. The first of the batch fails: nothing under it to land; the rest land without it. Two bad ones are both found.
work B T8 bad1.txt BROKEN; work C T9 c3.txt c; work D T10 bad2.txt BROKEN; work E T11 e3.txt e; run
check "two bad ones go back, two good ones land" eval 'back B && back D && ! back C && ! back E && has c3.txt c && has e3.txt e && hasnt bad1.txt && hasnt bad2.txt && empty'
rm -f "$S"/relay/inbox/*

# 4. Two branches that conflict with each other: the later waits for its own turn, and is judged against what landed.
work B T12 shared.txt "two, by b"; work C T13 shared.txt "two, by c"; work D T14 d4.txt d; run
check "the first of a conflicting pair lands, the second goes back" eval 'has shared.txt "two, by b" && back C && ! back B && has d4.txt d && empty'
check "it was left out of the batch, not failed with it" said "MERGE batch: T13 (lane C) waits for its own turn: rebase onto main with T12 conflicts in shared.txt"
rm -f "$S"/relay/inbox/*
work B T15 shared.txt BROKEN; work C T16 shared.txt "fine, by c"; run
check "a branch that conflicts only with one that never lands is not sent back: it lands" eval 'has shared.txt "fine, by c" && back B && ! back C && empty'
rm -f "$S"/relay/inbox/*

# 5. MERGE_BUMP: each branch of a batch gets its own version.
printf 'MERGE_BUMP=on\nMERGE_VERSION_FILE=VERSION\n' >>"$C"
work B T17 b5.txt b; work C T18 c5.txt c; run
check "each branch raises the version" eval 'has VERSION 1.4.11 && G -C "$R" show main:CHANGELOG.md | grep -q "^## 1.4.10 " && G -C "$R" show main:CHANGELOG.md | grep -q "^## 1.4.11 "'
check "... and its landed line names it" eval 'said "T17 .* as v1.4.10, tests passed" && said "T18 .* as v1.4.11, tests passed"'
printf 'MERGE_BUMP=off\n' >>"$C"

# 6. A branch taken off the queue while the batch is tested does not land with it.
work B T19 b6.txt b; work C T20 c6.txt c; echo "'$CCP' merge remove C" >"$WORK/during"; run >/dev/null
check "a branch removed during the test stays off main" hasnt c6.txt
"$CCP" merge run
check "... and the other lands on the next run" eval 'has b6.txt b && hasnt c6.txt && empty'

# 7. The machine is held while a batch is being split: what passed lands, the rest waits.
work B T21 b7.txt b; work C T22 c7.txt c; work D T23 d7.txt BROKEN; work E T24 e7.txt e
echo "rm -f '$WORK/during.ran'; printf 'sleep 0; echo HOLD >\"$WORK/hold\"\n' >'$WORK/during'" >"$WORK/during"; run
check "what passed before the hold lands" eval 'has b7.txt b && has c7.txt c'
check "nobody is blamed yet, and the rest stays queued" eval '! back D && [ "$(grep -c "" "$S/merge/queue")" = 2 ]'
echo FREE >"$WORK/hold"; run
check "once it is free the failing one goes back and the last one lands" eval 'back D && ! back E && has e7.txt e && hasnt d7.txt && empty'
rm -f "$S"/relay/inbox/*

# 8. The target checked out with uncommitted changes: nothing is tested until it can land, and it is said once.
work B T25 b8.txt b; echo dirty >>"$R/VERSION"; run; run
check "no test is run while main cannot move" runs 0
check "the reason is logged once" test "$(grep -c 'with work going on' "$LOG")" = 1
G -C "$R" checkout -q -- VERSION; run
check "it lands once main is clean" has b8.txt b

# 9. MERGE_LAND=push: a batch is one push; a lane that queued twice; MERGE_BATCH=1 tests each on its own.
git clone -q --bare "$R" "$WORK/origin.git"; G -C "$R" remote add origin "$WORK/origin.git"; G -C "$R" fetch -q origin
printf 'MERGE_LAND=push\n' >>"$C"; BASE=origin/main
printf '#!/bin/sh\necho push >>"%s/pushes"\n' "$WORK" >"$WORK/origin.git/hooks/post-receive"; chmod +x "$WORK/origin.git/hooks/post-receive"
work B T26 b9.txt b; work C T27 c9.txt c; run
check "a batch is pushed once" eval '[ "$(grep -c "" "$WORK/pushes")" = 1 ] && git -C "$WORK/origin.git" show main:b9.txt >/dev/null && git -C "$WORK/origin.git" show main:c9.txt >/dev/null'
G -C "$R" fetch -q origin; work B T28 b10.txt b; printf 'more\n' >"$(dir B)/b11.txt"; G -C "$(dir B)" add -A; G -C "$(dir B)" commit -q -m "T28: more"; "$CCP" merge add B >/dev/null; work C T29 c10.txt c; run
check "a lane queued twice lands both, once" eval 'empty && [ "$(git -C "$WORK/origin.git" log --format=%s main | grep -c "^T28:")" = 2 ] && git -C "$WORK/origin.git" show main:c10.txt >/dev/null'
G -C "$R" fetch -q origin; printf 'MERGE_BATCH=1\n' >>"$C"; work B T30 b12.txt b; work C T31 c12.txt c; run
check "MERGE_BATCH=1 tests each branch on its own" eval 'runs 2 && empty && git -C "$WORK/origin.git" show main:c12.txt >/dev/null'

# 10. status and doctor.
printf 'MERGE_BATCH=4\n' >>"$C"
check "status says how many land at a time" grep -q "up to 4 at a time" <<<"$("$CCP" merge)"
check "doctor says so too" grep -q "ok    up to 4 waiting branches are tested and landed together" <<<"$("$CCP" doctor 2>&1)"
printf 'MERGE_BATCH=lots\n' >>"$C"
check "doctor refuses a MERGE_BATCH that is not a number" grep -q "FAIL.*MERGE_BATCH lots" <<<"$("$CCP" doctor 2>&1)"

echo; echo "$pass passed, $fail failed"
[ "$fail" = 0 ] || { echo "kept $WORK"; exit 1; }
