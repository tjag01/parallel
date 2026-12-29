#!/usr/bin/env bash
# tests/review-restart-smoke.sh: finished work gets its review and its landing, once each, whatever stops the relay or the
# review's runner. Stand-ins for git, grep and mv stop the relay at an exact point; a stub claude is the reviewer.
# Its five parts run side by side, each with a home, a tmux server and a relay of its own: PARTS="2" runs only that one.
# Needs tmux and git. Run from the repo root: bash tests/review-restart-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-rr.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory"; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccprr.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; } && [ -n "$TMUX_TMPDIR" ] || { echo "no directory for the test's own tmux server"; exit 1; }
unset TMUX CC_PARALLEL_LANE CC_PARALLEL_CONF CC_PARALLEL_STATUS
export GIT_ALLOW_PROTOCOL=file; cd "$WORK" || exit 1
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-100}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
finish() { tmux kill-server 2>/dev/null; : >"$HOME/end"; }   # end: a reviewer that still waits stops too
G() { git -c user.email=t@example.com -c user.name=t "$@"; }

setup() { # PART: from here on this shell is that part, with its own everything
W="$WORK/$1"; export TMUX_TMPDIR="$TMUX_TMPDIR/$1" HOME="$W/home" XDG_CONFIG_HOME="$W/home/.config" XDG_STATE_HOME="$W/home/.local/state"
mkdir -p "$HOME/Downloads" "$W/bin" "$TMUX_TMPDIR" || exit 1; trap finish EXIT
S="$XDG_STATE_HOME/cc-parallel"; ST="$S/status"; RV="$S/reviews"; LOG="$S/relay/log/relay.log"
# The reviewer. It notes each round, its pid and its runner's; then does what the lane's mode file says, else approves.
# wait: approves once $HOME/go-LANE is there. wrote: writes its verdict, then waits. half: a verdict cut short, then
# waits. ask: asks for changes, the first time. crash: takes its runner and itself down, every time.
cat >"$W/bin/claude" <<'STUB'
#!/usr/bin/env bash
case " $* " in *" -p "*) ;; *) exit 0 ;; esac
out="$(sed -n 's/.*Write \([^ ]*\) and nothing else.*/\1/p' | head -n 1)"; l="${out%/*}"; l="${l##*/}"; l="${l%%-*}"
mode=""; [ -f "$HOME/mode-$l" ] && mode="$(cat "$HOME/mode-$l")"
cat "$XDG_STATE_HOME/cc-parallel/reviews/run.d/pid" >"$HOME/runner-$l" 2>/dev/null; echo $$ >"$HOME/pid-$l"; echo run >>"$HOME/rounds-$l"
hold() { while [ ! -e "$HOME/go-$l" ] && [ ! -e "$HOME/end" ]; do sleep 0.1; done; }
case "$mode" in
  wait) hold ;;
  wrote) printf 'VERDICT: approve\n' >"$out"; hold ;;
  half) printf 'VERDICT: changes\n' >"$out"; hold ;;
  ask) printf 'VERDICT: changes\n1. add a test\n' >"$out"; exit 0 ;;
  crash) sleep 0.3; kill -9 "$(cat "$HOME/runner-$l")" $$ ;;
esac
printf 'VERDICT: approve\n' >"$out"
STUB
# A stand-in kills the relay once when the file stop-TOOL is there and its pattern matches the arguments; or the process
# whose pid is in the file that stop-who names.
for x in git grep mv seq cat; do
  cat >"$W/bin/$x" <<STUB
#!/bin/sh
if [ -s "$W/stop-$x" ]; then
  read -r pat <"$W/stop-$x"
  who="$S/relay/log/relay.pid"; [ -s "$W/stop-who" ] && read -r who <"$W/stop-who"
  case "\$*" in \$pat) if [ -s "\$who" ]; then read -r p <"\$who"; rm -f "$W/stop-$x"; kill -9 "\$p"; exit 1; fi ;; esac
fi
exec "$(command -v "$x")" "\$@"
STUB
done
chmod +x "$W"/bin/*; export PATH="$W/bin:$PATH"

R="$W/repo"; git init -q -b main "$R"; echo one >"$R/a.txt"; G -C "$R" add -A && G -C "$R" commit -q -m init
"$CCP" init --repo "$R" --lanes 8 >/dev/null
C="$XDG_CONFIG_HOME/cc-parallel/config"
printf 'POLL=1\nHOLD_MIN_FREE_MB=\nCLAUDE_BIN=%q\nREVIEW=on\nMERGE_QUEUE=on\nMERGE_EVERY=3\nREVIEW_RETRIES=1\nREVIEW_RETRY_WAIT=1\n' "$W/bin/claude" >>"$C"
D() { printf '%s' "$R-lanes/$(tr '[:upper:]' '[:lower:]' <<<"$1")"; }   # LANE -> its worktree
sha() { cat "$HOME/sha-$1"; }   # LANE -> the commit its last done stood at
work() { # LANE CODE [MODE]: the lane, launched on CODE as launch records it, commits and runs done
  : >"$HOME/rounds-$1"; rm -f "$HOME/go-$1" "$HOME/mode-$1"; [ -z "${3:-}" ] || echo "$3" >"$HOME/mode-$1"
  printf '%s %s opus task -\n' "$(date +%s)" "$2" >"$ST/$1.sprint"; printf '# %s\n' "$2" >"$HOME/Downloads/$2.md"; echo "$2.md" >"$ST/$1.file"
  echo "$2" >"$(D "$1")/$2.txt"; G -C "$(D "$1")" add -A; G -C "$(D "$1")" commit -q -m "$2"; G -C "$(D "$1")" rev-parse HEAD >"$HOME/sha-$1"
  sleep 1; "$CCP" "done" "$2" --lane "$1" >/dev/null; }
rdir() { local s; s="$(sha "$1")"; printf '%s' "$RV/$1-${s:0:12}"; }
st() { cut -d' ' -f1 "$(rdir "$1")/state" 2>/dev/null; }
rounds() { grep -c run "$HOME/rounds-$1"; }
gate() { cat "$ST/$1.gate" 2>/dev/null; }
logged() { grep -c -- "$1" "$LOG"; }
once() { # LANE CODE: one round, one landing, and the gate open
  wait_for "[ \"\$(logged 'MERGE $1: $2 .* landed')\" = 1 ] && [ ! -e '$ST/$1.gate' ]" && [ "$(rounds "$1")" = 1 ] && [ "$(logged "MERGE $1: $2 .* queued to land")" = 1 ]; }
relay_gone() { wait_for "! kill -0 \"\$(cat '$S/relay/log/relay.pid')\" 2>/dev/null" 160; }
relay_again() { rm -f "$W"/stop-*; tmux kill-window -t "=parallel:relay" 2>/dev/null; relay_gone; rm -f -- "${S:?}/relay/log/relay.pid"   # its pid may be another's by now
  "$CCP" up --no-restore >/dev/null 2>&1; }
stop_at() { printf '%s\n' "$2" >"$W/stop-$1"; }   # TOOL PATTERN
down() { kill -9 "$(cat "$HOME/runner-$1")" "$(cat "$HOME/pid-$1")" 2>/dev/null; }   # LANE: its runner and its round, as in a power cut
mkdir -p "$ST"; work H H0   # before the relay first runs: never reviewed
"$CCP" up >/dev/null; wait_for "[ -s '$S/relay/log/heartbeat' ]"
}

part1() {
# 1. Nothing goes wrong: one review, one landing.
work B B1
check "a normal done is reviewed once and lands once" once B B1

# 2. The relay killed while it takes a done in.
stop_at git '*rev-list --count*..*'; work C C1 wait; relay_gone
echo more >"$(D C)/later.txt"; G -C "$(D C)" add -A; G -C "$(D C)" commit -q -m "after done"   # not part of the done
relay_again
check "killed before the review was made: the next relay makes it" wait_for '[ "$(st C)" = running ]'
check "... and the lane's gate waits for it" [ "$(gate C)" = "review C-$(sha C | cut -c1-12)" ]
: >"$HOME/go-C"
check "... reviewed once, landed once, and the gate opens" once C C1
check "... only the commit that was handed in" [ "$(find "$RV" -maxdepth 1 -name 'C-*' | grep -c '')" = 1 ]
stop_at git '*log --no-walk=unsorted --stat*'; work D D1; relay_gone; relay_again
check "killed with the review half made: it is made whole, once" once D D1
check "... with its diff" grep -q '^+D1' "$(rdir D)/diff.patch"
stop_at grep '-c ^commit *'; work E E1; relay_gone; relay_again
check "killed just after the review was queued: one review, one landing" once E E1
stop_at mv '*.seen-F'; work F F1 wait; relay_gone; relay_again
wait_for '[ "$(st F)" = running ]'; check "killed before it noted the done as seen: the gate still waits" [ "$(gate F)" = "review F-$(sha F | cut -c1-12)" ]
: >"$HOME/go-F"; check "... one review, one landing" once F F1
: >"$RV/.seen-B"; : >"$RV/.seen-H"; sleep 3
check "a cut-off .seen brings no old done back" bash -c "[ \"\$(ls -d '$RV'/[BH]-* | grep -c '')\" = 1 ] && [ \"\$(grep -c 'MERGE B: .* landed' '$LOG')\" = 1 ]"

}
part2() {
# 3. The runner killed. G's takes it down every time and is looked at last; the rest go on beside it.
work G G1 crash; work B B2 half; wait_for '[ "$(rounds B)" = 1 ]'; down B
check "runner and round killed: back in line, and the gate waits" wait_for "[ \"\$(logged 'REVIEW B: B2.*back in line (restart 1 of 2)')\" = 1 ] && [ -e '$ST/B.gate' ]"
: >"$HOME/mode-B"
check "... the second round completes, and it lands" wait_for "[ \"\$(logged 'MERGE B: B2 .* landed')\" = 1 ] && [ ! -e '$ST/B.gate' ]"
check "... two rounds in all, one restart, one verdict" [ "$(rounds B) $(logged 'REVIEW B: B2.*back in line') $(logged 'REVIEW B: B2 .* approve ')" = "2 1 1" ]
work C C2 wait; wait_for '[ "$(rounds C)" = 1 ]'; kill -9 "$(cat "$S/relay/log/relay.pid")"; relay_gone; relay_again
sleep 7; check "a live runner is left alone when the relay restarts" [ "$(rounds C) $(st C) $(logged 'REVIEW C: C2.*runner was stopped')" = "1 running 0" ]
: >"$HOME/go-C"; check "... and its review counts, once" once C C2
work D D2 wait; wait_for '[ "$(rounds D)" = 1 ]'; kill -9 "$(cat "$HOME/runner-D")"
work E E2 wrote; wait_for '[ "$(rounds E)" = 1 ]' && down E   # beside D's
sleep 7; check "a round that outlived its runner gets no second one beside it" [ "$(rounds D) $(st D)" = "1 running" ]
: >"$HOME/go-D"; check "... its verdict is used" once D D2
check "a verdict written before the runner was killed is used" once E E2
"$CCP" review H >"$W/hand" 2>&1 & h=$!   # its commit is from before the reviews; mode-H is not there yet
wait_for '[ "$(rounds H)" = 1 ]'; wait "$h" 2>/dev/null; check "a review by hand works" [ "$(st H)" = approve ]
echo x >"$(D H)/x.txt"; G -C "$(D H)" add -A; G -C "$(D H)" commit -q -m x; G -C "$(D H)" rev-parse HEAD >"$HOME/sha-H"; : >"$HOME/rounds-H"; echo wait >"$HOME/mode-H"
"$CCP" review H >"$W/hand" 2>&1 & h=$!
wait_for '[ "$(rounds H)" = 1 ]'; { kill -9 "$h" "$(cat "$HOME/pid-H")"; wait "$h"; } 2>/dev/null
check "a review by hand that was killed ends as an error, not run again unasked" wait_for '[ "$(st H) $(rounds H)" = "error 1" ]'

# 4. A round that always takes its runner down comes to an end.
check "a round that takes its runner down each time ends as a failed review" wait_for '[ "$(st G)" = error ]' 160
check "... after two restarts and the one retry" [ "$(rounds G) $(logged 'REVIEW G: G1.*back in line')" = "4 2" ]
check "... and the gate opens" wait_for '[ ! -e "$ST/G.gate" ]' 8
}
part3() {
# 5. Work that cannot be taken in comes to an end too.
echo later >"$(D F)/F2.txt"; G -C "$(D F)" add -A; G -C "$(D F)" commit -q -m F2; s="$(G -C "$(D F)" rev-parse --short=12 HEAD)"; : >"$RV/F-$s"   # no directory can be made there
sleep 1; "$CCP" "done" F2 --lane F >/dev/null
check "work that cannot be taken in is given up after five tries, and says so" wait_for "[ \"\$(logged 'REVIEW F: F2 could not be taken in, 5 tries')\" = 1 ]"
sleep 2; check "... once, with the gate open" bash -c "[ \"\$(grep -c 'F2 could not be taken in' '$LOG')\" = 1 ] && [ ! -e '$ST/F.gate' ]"

# 6. The merge queue without reviews: one landing.
echo 'REVIEW=off' >>"$C"; relay_again
stop_at grep "-c  $S/merge/queue"; work B B3; relay_gone
check "killed as the work joins the queue: the gate is there" [ "$(gate B)" = "merge $(sha B)" ]
relay_again; check "... it lands once, and the gate opens" wait_for "[ \"\$(logged 'MERGE B: B3 .* landed')\" = 1 ] && [ ! -e '$ST/B.gate' ]"
stop_at git '*rev-list --count*..*'; work C C3; relay_gone; relay_again
check "killed before it joined the queue: it lands" wait_for "[ \"\$(logged 'MERGE C: C3 .* landed')\" = 1 ]"
stop_at mv '*.seen-D'; work D D3; relay_gone; "$CCP" merge run >/dev/null 2>&1; relay_again; sleep 3
check "landed while the relay was down: not queued again" [ "$(logged 'MERGE D: D3 .* landed') $(logged 'MERGE D: D3 .* queued') $(logged 'MERGE D: D3 .* already')" = "1 1 0" ]
check "nothing landed twice" bash -c "[ -z \"\$(git -C '$R' log --format=%s main | sort | uniq -d)\" ]"

}
part4() {
# 7. More ways to find a review whose runner is gone.
work G G1 wait; wait_for '[ "$(rounds G)" = 1 ]'; down G; : >"$(rdir G)/superseded"
check "handed over again meanwhile: a killed review of the older work is not run again" wait_for '[ "$(st G) $(rounds G)" = "superseded 1" ]'
work H H1 wait; wait_for '[ "$(rounds H)" = 1 ]'; kill -9 "$(cat "$HOME/runner-H")"; : >"$HOME/mode-H"
echo "running $(($(date +%s) - 2000)) opus" >"$(rdir H)/state"
check "a round without a runner that is long past REVIEW_TIMEOUT is stopped, and runs again" wait_for "[ \"\$(logged 'MERGE H: H1 .* landed') \$(rounds H)\" = '1 2' ]"
work E E1 wait; wait_for '[ "$(rounds E)" = 1 ]'; down E; : >"$HOME/mode-E"
for x in "$RV/run.d/pid" "$(rdir E)/runner"; do [ -f "$x" ] && { read -r _ b <"$x"; echo "$$${b:+ $b}" >"$x"; }; done   # another process, this script, has its pid now
check "after a reboot that gave the runner's pid to another process, it runs again" wait_for "[ \"\$(logged 'MERGE E: E1 .* landed') \$(rounds E)\" = '1 2' ]"
}
part5() {
# 8. A runner killed while it acts on a verdict, or on a landing.
echo "$RV/run.d/pid" >"$W/stop-who"
stop_at seq '1 50'; work B B1; wait_for '[ ! -e "$W/stop-seq" ]'
check "killed between an approval and the merge queue: it still lands, once, and the gate opens" once B B1
check "... and is on record as approved, once" [ "$(st B) $(grep -c ' B1 approve ' "$RV/log")" = "approve 1" ]
stop_at cat '-- */verdict.md'; work C C1 ask; wait_for '[ ! -e "$W/stop-cat" ]'
check "killed before the findings went back to the lane: they still go, once" wait_for '[ "$(logged "SEND-BACK C: C1_") $(st C)" = "1 changes" ]'
echo "$S/merge/run.d/pid" >"$W/stop-who"
stop_at mv '*merge/queue.[0-9]* *merge/queue'; work D D1; wait_for '[ ! -e "$W/stop-mv" ]'
check "a merge runner killed as it takes landed work off the queue: the queue empties and the gate opens" wait_for '[ ! -s "$S/merge/queue" ] && [ ! -e "$ST/D.gate" ] && [ "$(logged "MERGE D: D1 .* landed")" = 1 ]'
rm -f "$W/stop-who"; work E E1 wait; wait_for '[ "$(rounds E)" = 1 ]'
mkdir -p "$S/merge/queue.lock"; echo $$ >"$S/merge/queue.lock/pid"; : >"$HOME/go-E"; wait_for "[ \"\$(logged 'MERGE E: the queue stayed locked')\" -ge 1 ]"; rm -rf -- "${S:?}/merge/queue.lock"
check "approved while the merge queue was locked: it is tried again, and lands" wait_for "[ \"\$(logged 'MERGE E: E1 .* landed')\" = 1 ] && [ ! -e '$ST/E.gate' ]"

# 9. The first start after an update from a version that left a review half done: the lane has moved on since.
work F F1 wait; wait_for '[ "$(rounds F)" = 1 ]'; old="$(rdir F)"; kill -9 "$(cat "$S/relay/log/relay.pid")"; relay_gone; down F
rm -f -- "${old:?}/runner" "$old/round.pid"; echo "running $(($(date +%s) - 90000)) opus" >"$old/state"; relay_again
check "a review an older version left half done is not run again, and says so" wait_for "[ \"\$(cut -d' ' -f1 '$old/state')\" = error ] && [ \"\$(logged 'REVIEW F: F1 was left half done')\" = 1 ]"
sleep 3; check "... its work does not land by itself, and the gate opens" bash -c "[ ! -e '$ST/F.gate' ] && [ -z \"\$(git -C '$R' log --format=%s --grep=F1 main)\" ]"
}
for p in ${PARTS:-1 2 3 4 5}; do ( setup "$p"; "part$p"; [ "$fail" = 0 ] || tail -n 80 "$LOG" ) >"$WORK/out$p" 2>&1 & done; wait
cat "$WORK"/out?; pass="$(cat "$WORK"/out? | grep -c '^ok ')"; fail="$(cat "$WORK"/out? | grep -c '^FAIL ')"
[ -z "${KEEP:-}" ] || echo "kept $WORK"
echo "$pass passed, $fail failed"
[ "$fail" = 0 ] && { [ -n "${PARTS:-}" ] || [ "$pass" = 41 ]; }   # 41: a part that stopped half way is a failure too
