#!/usr/bin/env bash
# tests/delivery-smoke.sh: what the relay types arrives once, whatever stops the relay, and never answers a question.
# A stand-in tmux and ln stop the relay at an exact point. Needs tmux and git. Run from the repo root: bash tests/delivery-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-dl.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory"; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpdl.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; } && [ -n "$TMUX_TMPDIR" ] || { echo "no directory for the test's own tmux server"; exit 1; }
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

S="$XDG_STATE_HOME/cc-parallel"; LOG="$S/relay/log/relay.log"; IN="$S/relay/inbox"; P="$HOME/Downloads"; Q="$S/tasks"
# A stub claude that logs its start, each line it gets and its end. "ask" makes it show a permission prompt as the real one
# draws it; the next line answers that. "echo" shows a screen that only looks a little like one.
cp "$(command -v bash)" "$WORK/stub/claude"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$WORK/stub/claude" "$WORK/stub/claude.sh" >"$WORK/bin/claude"; chmod +x "$WORK/bin/claude"
cat >"$WORK/stub/ask" <<'STUB'
 Bash command
 touch x
 Do you want to proceed?
 ❯ 1. Yes
   2. Yes, and don't ask again for touch commands
   3. No
 esc to cancel · tab to amend
STUB
cat >"$WORK/stub/claude.sh" <<STUB
L="\$HOME/log-\$CC_PARALLEL_LANE"
echo "START \$(printf '%s ' "\$@" | grep -o '[A-Za-z0-9_-]*\.md' | head -n 1)" >>"\$L"
while IFS= read -r line; do
  case "\$line" in
    ask) clear; cat "$WORK/stub/ask"; IFS= read -r line; echo "ANSWER \$line" >>"\$L"; clear ;;
    echo) clear; printf '❯ 1. do this, then esc\n● ok\n✻ Working (esc to interrupt)\n' ;;
    /exit) echo END >>"\$L"; exit 0 ;;
    *) echo "IN \$line" >>"\$L" ;;
  esac
done
STUB
# Stand-ins that act once, when the file named after them is there, and are the real tool otherwise.
RT="$(command -v tmux)"; RL="$(command -v ln)"
cat >"$WORK/bin/tmux" <<STUB
#!/bin/sh
relay() { cat "$S/relay/log/relay.pid"; }
once() { [ -e "$WORK/\$1" ] && rm -f "$WORK/\$1"; }
case "\$*" in
  "send-keys "*" Enter") "$RT" "\$@"; rc=\$?; once stop-after-enter && kill -9 "\$(relay)"; exit \$rc ;;
  "send-keys "*" -l -- "*)
    "$RT" "\$@"; rc=\$?
    once stop-all-before-enter && kill -9 "\$(relay)" \$PPID
    once ask-before-enter && { clear=\$(printf '\033[2J\033[H'); { printf '%s' "\$clear"; cat "$WORK/stub/ask"; } >"\$("$RT" display-message -p -t "\$3" '#{pane_tty}')"; }
    exit \$rc ;;
esac
exec "$RT" "\$@"
STUB
cat >"$WORK/bin/ln" <<STUB
#!/bin/sh
"$RL" "\$@"; rc=\$?
case "\$*" in *-launch.txt) [ -e "$WORK/stop-after-ln" ] && rm -f "$WORK/stop-after-ln" && kill -9 "\$(cat "$S/relay/log/relay.pid")" ;; esac
exit \$rc
STUB
chmod +x "$WORK/bin/tmux" "$WORK/bin/ln"
export PATH="$WORK/bin:$PATH"

R="$WORK/repo"; git init -q -b main "$R"; echo one >"$R/a.txt"; G -C "$R" add -A && G -C "$R" commit -q -m init
"$CCP" init --repo "$R" --lanes 8 >/dev/null
C="$XDG_CONFIG_HOME/cc-parallel/config"
printf 'POLL=1\nHOLD_MIN_FREE_MB=\nCLAUDE_BIN=%q\nTASK_LANES="G H"\n' "$WORK/bin/claude" >>"$C"
t() { printf '# %s · a task\n**Files:** %s/*\n' "$1" "$1" >"$P/$1.md"; }
win() { "$RT" "$1" -t "parallel:$2" "${@:3}"; }
key() { win send-keys "$1" -l -- "$2"; win send-keys "$1" Enter; }   # LANE LINE: as a person would type it
got() { cat -- "$HOME/log-$1" 2>/dev/null; }
n() { got "$1" | grep -c -- "$2"; }   # LANE PATTERN -> how many lines
relay_gone() { wait_for "! kill -0 \"\$(cat '$S/relay/log/relay.pid')\" 2>/dev/null"; }
relay_again() { "$RT" kill-window -t "=parallel:relay" 2>/dev/null; "$CCP" up --no-restore >/dev/null 2>&1; }
for x in A1 A2 A3 A4 A5 B1 C1 C2 D1 E1 E2 F1 N1 N2 N3 N4 N5; do t "$x"; done
"$CCP" up >/dev/null; wait_for "[ -s '$S/relay/log/heartbeat' ]"

# 1. A lane that asks something gets no Enter from the relay.
for l in A B C D; do "$CCP" queue "$l" "${l}1.md" opus task >/dev/null; done
check "four lanes start" wait_for '[ "$(cat "$HOME"/log-[ABCD] 2>/dev/null | grep -c START)" = 4 ]'
key A ask; wait_for "win capture-pane A -p | grep -q 'Do you want'"
"$CCP" send A N1.md >/dev/null
check "a note for a lane that shows a permission prompt is held, and says why" wait_for "grep -q 'HOLD A-.*-relay.txt: lane A is asking something' '$LOG'" 40
sleep 2; check "nothing answered the prompt" [ "$(n A ANSWER)" = 0 ]
key A "3 by hand"
check "answered by hand, the note then arrives, once" wait_for '[ "$(n A "IN Read .*N1.md")" = 1 ]'
check "the only answer was the one by hand" [ "$(got A | grep ANSWER)" = "ANSWER 3 by hand" ]
key A ask; wait_for "win capture-pane A -p | grep -q 'Do you want'"
"$CCP" queue A A2.md opus task --exit >/dev/null
check "/exit is not typed at a prompt either" wait_for "grep -q 'HOLD A-.*-launch.txt: lane A is asking something' '$LOG'" 40
check "so it answers nothing" [ "$(n A ANSWER)" = 1 ]
key A "3 by hand"; check "then the session ends and the next one starts" wait_for '[ "$(got A | tail -n 1)" = "START A2.md" ]'
: >"$WORK/ask-before-enter"; "$CCP" send A N2.md >/dev/null
check "a prompt that opens while the note goes in gets no Enter" bash -c "for i in \$(seq 60); do grep -q 'HOLD A-.*-relay.txt: lane A is asking something' <(tail -n 2 '$LOG') && exit 0; sleep 0.25; done; exit 1"
check "the note did not go in" [ "$(n A N2.md)" = 0 ]
printf '\033[2J\033[H' >"$(win display-message A -p '#{pane_tty}')"
check "once the prompt is gone it arrives whole, once" wait_for '[ "$(got A | grep -c "^IN Read [^ ]*N2.md whole")" = 1 ]'
key A echo; sleep 0.5; "$CCP" send A N3.md >/dev/null
check "text that only resembles a prompt holds nothing" wait_for '[ "$(n A "IN Read .*N3.md")" = 1 ]' 40

# 2. The relay killed after Enter, before it has filed what it typed.
: >"$WORK/stop-after-enter"; "$CCP" send B N4.md >/dev/null; relay_gone; relay_again
check "a killed relay's note is filed by the next one" wait_for "grep -q 'SENT B-.*-relay.txt' '$LOG'"
sleep 2; check "and was typed once" [ "$(n B N4.md)" = 1 ]
: >"$WORK/stop-after-enter"; "$CCP" queue E E1.md opus task >/dev/null; relay_gone; relay_again
check "a killed relay's launch is filed by the next one" wait_for "grep -q 'SENT E-.*-launch.txt' '$LOG'"
"$CCP" "done" E1 --lane E >/dev/null; key E /exit; sleep 4
check "and does not start again when its session has ended" [ "$(n E START)" = 1 ]
key C /exit; wait_for '[ "$(n C END)" = 1 ]'; sleep 1
: >"$WORK/stop-after-enter"; "$CCP" queue C C2.md opus task --exit >/dev/null; relay_gone; relay_again
wait_for "grep -q 'SENT C-.*-launch.txt: .*C2' '$LOG'"; sleep 2
check "an --exit launch does not end the session it has just started" [ "$(got C | tail -n 1)" = "START C2.md" ]
check "... which started once" [ "$(n C "START C2.md")" = 1 ]
# Everything killed before Enter (a power cut takes the child that types with it): the line stands there without Enter.
: >"$WORK/stop-all-before-enter"; "$CCP" send D N5.md >/dev/null; relay_gone; relay_again
check "a note cut off before its Enter is typed again after a look" wait_for "grep -q 'RETYPE D-' '$LOG'"
check "and arrives whole" wait_for '[ "$(got D | grep -c "^IN Read [^ ]*N5.md whole")" = 1 ]'
sleep 2; check "once" [ "$(n D N5.md)" = 1 ]

# 3. A launch counts as out only when the lane has started it.
win send-keys F -l 'git sta'; "$CCP" queue F F1.md opus task >/dev/null
check "text left at the shell prompt does not spoil a launch" wait_for '[ "$(n F "START F1.md")" = 1 ]' 60
key E 'while read -r _; do :; done'; "$CCP" queue E E2.md opus task >/dev/null   # a shell that swallows the line
check "a launch the lane does not start is held" wait_for "grep -q 'HOLD E-.*: typed into lane E; waiting for the lane to start it' '$LOG'" 60
E="$(cd "$IN" && ls E-*-launch.txt 2>/dev/null)"
check "it stays in the inbox and is not logged as sent" bash -c "[ -n '$E' ] && ! grep -q 'SENT $E' '$LOG'"
win send-keys E C-c; [ -n "$E" ] && printf 'typed %s %s 1\n' "$(($(date +%s) - 61))" "$(cat "$S/relay/log/relay.pid")" >"$IN/.typing-$E"
check "after a minute it is typed again, with a warning" wait_for "grep -q 'WARN $E: typed into lane E' '$LOG'" 40
check "and starts" wait_for '[ "$(n E "START E2.md")" = 1 ]'
check "no marker is left behind" bash -c "sleep 2; ! ls -A '$IN' | grep -qE '^\.(typing|started)-'"
check "the same line run again is refused" bash -c "! '$CCP' launch E E2.md opus task '$E' >'$WORK/o' 2>&1 && grep -q 'no longer in the inbox' '$WORK/o'"
key B /exit; wait_for '[ "$(n B END)" = 1 ]'; sleep 1; t B2
"$CCP" queue B B2.md opus task >/dev/null   # the relay's window closed (the documented restart) between the line and its Enter
for _ in $(seq 400); do grep -q 'launch B B2' <<<"$(win capture-pane B -p -J)" && break; sleep 0.02; done
"$RT" kill-window -t "=parallel:relay"; sleep 1.5; "$CCP" up --no-restore >/dev/null 2>&1
check "closing the relay's window half way through a launch still starts it" wait_for "grep -q 'SENT B-.*B2' '$LOG'" && sleep 2
check "once" [ "$(n B "START B2.md")" = 1 ]
check "a relay stopped by TERM finishes the line first" bash -c "'$CCP' send A N4.md >/dev/null; for i in \$(seq 200); do ls -A '$IN' | grep -q '^\.typing-A' && break; sleep 0.05; done; kill \$(cat '$S/relay/log/relay.pid'); sleep 2; grep -q 'SENT A-.*N4' '$LOG' && tail -n 1 '$LOG' | grep -q 'EXIT relay' && [ \"\$(grep -c N4.md '$HOME/log-A')\" = 1 ]"
relay_again

# 4. The shared queue gives a task to one lane.
t Q1; : >"$WORK/stop-after-ln"; "$CCP" tasks add Q1.md >/dev/null; relay_gone; relay_again
check "a relay killed as it gives a task out: the task starts" wait_for '[ "$(cat "$HOME"/log-[GH] 2>/dev/null | grep -c "START Q1.md")" -ge 1 ]'
sleep 4; check "in one lane only" [ "$(cat "$HOME"/log-[GH] 2>/dev/null | grep -c "START Q1.md")" = 1 ]
check "and its record follows it" bash -c "ls '$Q/run' | grep -q . && [ -z \"\$(ls '$Q/queue')\" ]"
t Q2; : >"$WORK/stop-after-enter"; "$CCP" tasks add Q2.md >/dev/null; relay_gone
r="$(grep -l Q2.md "$Q"/sent/*.task)"; sed "s/^sent=.*/sent=$(($(date +%s) - 400))/" "$r" >"$WORK/r"; cp "$WORK/r" "$r"; relay_again
check "a task whose launch was typed is not taken back as late" wait_for "grep -l Q2.md '$Q'/run/*.task >/dev/null 2>&1"
check "and starts once" [ "$(cat "$HOME"/log-[GH] | grep -c "START Q2.md")" = 1 ]

echo "$pass passed, $fail failed"
[ "$fail" = 0 ] || { tail -n 60 "$LOG"; exit 1; }
