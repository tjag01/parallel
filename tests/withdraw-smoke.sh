#!/usr/bin/env bash
# tests/withdraw-smoke.sh: taking a queued launch back (cc-parallel withdraw), and one moved out of the inbox by hand.
# Needs tmux and git. Run from the repo root: bash tests/withdraw-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-wd.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpwd.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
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
f() { local c="$1"; shift; { printf '# %s · a task\n' "$c"; printf '%s\n' "$@"; } >"$P/$c.md"; }   # CODE HEADER-LINE...
done_() { sleep 1; "$CCP" "done" "$2" --lane "$1" >/dev/null; }
IN="$S/relay/inbox"; WD="$S/relay/withdrawn"
waiting() { local x; x="$(cd "$IN" && ls -- "$1"-*-"${2:-launch}".txt 2>/dev/null | head -n 1)"; printf '%s' "$x"; }   # LANE [KIND] -> its first inbox file

code() { cat -- "$ST/$1.code" 2>/dev/null | tr -d '[:space:]'; }
runs() { [ "$(code "$1")" = "$2" ] && grep -qs "/$2.md " "$HOME/claude-args-$1"; }   # LANE CODE

f R1; f R2; f R3; f R4
"$CCP" up >/dev/null; wait_for "[ -s '$S/relay/log/heartbeat' ]"

# 1. A held launch, taken back by lane name.
"$CCP" hold "tests" >/dev/null
"$CCP" queue A R1.md opus task >/dev/null; N="$(waiting A)"
check "a launch waits under a hold" wait_for "grep -q 'HOLD $N: held by hand' '$LOG'"
check "withdraw LANE takes it back and says how to queue it again" bash -c "'$CCP' withdraw A 'wrong lane; \$(x)' >'$WORK/o' && grep -q '^taken back: $N' '$WORK/o' && grep -q 'cc-parallel queue A R1.md opus task\$' '$WORK/o'"
check "it is in withdrawn/, not in the inbox" bash -c "[ -f '$WD/$N' ] && [ ! -e '$IN/$N' ]"
check "the log says so, with the reason kept to plain text" grep -q " WITHDRAW $N: taken back by hand, R1.md: wrong lane; (x)$" "$LOG"
check "status lists it" bash -c "'$CCP' status | grep -q 'taken back in the last 24 h: 1' && '$CCP' status | grep -q 'WITHDRAW $N'"
check "the dash lists it" bash -c "'$CCP' dash render >/dev/null 2>&1; grep -q 'Taken back .*24 h .* 1<' '$S/dash/index.html'"
check "a second withdraw says where it went" bash -c "'$CCP' withdraw $N 2>&1 | grep -q 'not waiting any more: it is in withdrawn/'"
check "a lane with nothing waiting is an error" bash -c "! '$CCP' withdraw A 2>/dev/null"
check "a path or a made-up name is an error" bash -c "! '$CCP' withdraw ../sent/x 2>/dev/null && ! '$CCP' withdraw A-x-launch.txt 2>/dev/null"

# 2. Two launches for one lane: named, not guessed.
"$CCP" queue A R1.md opus task >/dev/null; "$CCP" queue A R2.md opus task --exit >/dev/null
check "two waiting: withdraw LANE lists them and takes neither" bash -c "! '$CCP' withdraw A 2>'$WORK/o' && grep -q R1.md '$WORK/o' && grep -q R2.md '$WORK/o' && [ \"\$(ls '$IN' | grep -c '^A-')\" = 2 ]"
N2="$(grep -l R2.md "$IN"/A-*-launch.txt)"; N2="${N2##*/}"
check "one of them by its file name" bash -c "'$CCP' withdraw '${N2%.txt}' | grep -q 'queue A R2.md opus task --exit'"
"$CCP" release >/dev/null
check "the other still launches" wait_for "runs A R1"
check "the one taken back never does" bash -c "sleep 3; ! grep -q R2.md '$HOME/claude-args-A'"

# 3. A follow-on that waits for done; then one that is armed: the done it used is given back.
"$CCP" queue A R2.md opus task --after-done >/dev/null; N="$(waiting A)"
check "a follow-on waits for done" wait_for "grep -q 'HOLD $N: lane A has not run cc-parallel done' '$LOG'"
"$CCP" pause A >/dev/null; sleep 2
: >"$IN/.armed-$N"; : >"$IN/.exit-sent-$N"; echo x >"$ST/A.done.used"
check "one that already told the session to exit says so" bash -c "'$CCP' withdraw A | grep -q 'already told to exit'"
check "its markers leave with it" bash -c "[ -z \"\$(ls -A '$IN' | grep '^\.[ae]')\" ] && [ -e '$WD/.armed-$N' ]"
check "the done it had used is back" bash -c "[ -e '$ST/A.done' ] && grep -q 'DONE A: restored, $N was withdrawn' '$LOG'"
mv -- "$ST/A.done" "$WORK/old-done"

# 4. A relay, by name.
"$CCP" send A R3.md >/dev/null; N="$(waiting A relay)"
check "a relay is taken back by its name" bash -c "'$CCP' withdraw $N | grep -q 'cc-parallel send A R3.md'"

# 5. Moved by hand: noticed, also when it goes while the relay is down.
"$CCP" pause D >/dev/null; "$CCP" queue D R3.md opus task >/dev/null; N="$(waiting D)"
wait_for "grep -q 'HOLD $N' '$LOG'"; mv -- "$IN/$N" "$WD/"
check "a held launch moved away by hand is logged" wait_for "grep -q ' GONE $N: moved out of the inbox by hand, never sent; it is in withdrawn/' '$LOG'"
"$CCP" queue D R4.md opus task >/dev/null; N="$(waiting D)"; wait_for "grep -q 'HOLD $N' '$LOG'"
kill "$(cat "$S/relay/log/relay.pid")"; sleep 1.5; mv -- "$IN/$N" "$WORK/"; "$CCP" up >/dev/null
check "one that went while the relay was down too" wait_for "grep -q ' GONE $N: .* no longer under' '$LOG'"
sleep 14
check "each once" bash -c "[ \"\$(grep -c ' GONE ' '$LOG')\" = 2 ]"
check "what was taken back with withdraw, or sent, is not called gone" bash -c "! grep ' GONE ' '$LOG' | grep -qv ' GONE D-'"

# 6. The lock: a withdraw waits for the relay's look at the inbox; a lock left behind does not stop the relay.
sleep 60 & LP=$!
until [ -n "$(mkdir -v "$S/relay/inbox.lock" 2>/dev/null)" ]; do sleep 0.05; done; echo "$LP" >"$S/relay/inbox.lock/pid"
"$CCP" resume A >/dev/null; "$CCP" send A R3.md >/dev/null; N="$(waiting A relay)"
check "while a withdraw holds the inbox, nothing is sent" bash -c "sleep 3; [ -e '$IN/$N' ]"
kill "$LP"; wait "$LP" 2>/dev/null
check "once its holder is gone, the relay goes on" wait_for "grep -q ' SENT $N' '$LOG'"
check "the relay leaves no lock behind" wait_for "[ ! -e '$S/relay/inbox.lock' ]"

# 7. A launch from the shared queue is not given out again.
kill "$(cat "$S/relay/log/relay.pid")"; sleep 1.5; echo 'TASK_LANES="B"' >>"$C"
f SQ1; "$CCP" tasks add SQ1.md >/dev/null
sleep 60 & LP=$!; mkdir "$S/relay/inbox.lock"; echo "$LP" >"$S/relay/inbox.lock/pid"   # keeps the launch in the inbox until the hold is set
"$CCP" up >/dev/null
check "the shared queue gives a task to lane B" wait_for "[ -n \"\$(waiting B)\" ]"; N="$(waiting B)"
"$CCP" hold >/dev/null; kill "$LP"; wait "$LP" 2>/dev/null
check "taking it back says it is cancelled in the queue too" bash -c "'$CCP' withdraw B | grep -q 'cancelled there too'"
check "the relay cancels the task" wait_for "grep -q 'TASK SQ1: cancelled, its launch in lane B was taken back' '$LOG'"
"$CCP" release >/dev/null; sleep 4
check "no lane gets it" bash -c "[ -z \"\$(ls '$Q/queue' '$Q/sent' '$Q/run' | grep 'task\$')\" ] && [ ! -e '$HOME/claude-args-B' ]"

echo "withdraw-smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
