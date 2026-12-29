#!/usr/bin/env bash
# tests/remote-once-smoke.sh: what the relay types into a lane on another machine arrives once and is never lost, also
# when ssh fails before it did anything, or after the Enter so that only its answer is lost. The stand-in `ssh` fails at
# an exact point. Needs tmux, git and tar. Run from the repo root: bash tests/remote-once-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-ro.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory"; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpro.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; } && [ -n "$TMUX_TMPDIR" ] || { echo "no directory for the test's own tmux server"; exit 1; }
RTMUX="$(mktemp -d "${T%/}/ccprr.XXXX")" && [ -n "$RTMUX" ] || { echo "no directory for the other machine's tmux server"; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
RH="$WORK/rhome"                                       # the host's home
mkdir -p "$HOME/Downloads" "$RH" "$WORK/bin" "$WORK/stub"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-48}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
RT="$(command -v tmux)"
rtmux() { TMUX_TMPDIR="$RTMUX" "$RT" "$@"; }           # the host's tmux server
finish() { "$RT" kill-server 2>/dev/null; rtmux kill-server 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT

S="$XDG_STATE_HOME/cc-parallel"; LOG="$S/relay/log/relay.log"; IN="$S/relay/inbox"; P="$HOME/Downloads"
# The stand-in ssh runs the command here, with the host's home and tmux server. A file <what>-<lane> makes it act once: "drop"
# fails the next call that types into that lane, before it runs; "lose" fails the next one that presses Enter there, after
# it ran; "kill" does that and kills the relay, and "off" does it and leaves the host out of reach until "down" is removed.
cat >"$WORK/bin/ssh" <<STUB
#!/usr/bin/env bash
while [ \$# -gt 0 ]; do case "\$1" in -o) shift 2 ;; --) shift; break ;; -*) shift ;; *) break ;; esac; done
shift
case "\$*" in *parallel-lane-E*) l=E ;; *) l=F ;; esac
once() { [ -e "$WORK/\$1-\$l" ] && mv -f "$WORK/\$1-\$l" "$WORK/\$1-\$l.did"; }
[ ! -e "$WORK/down" ] || exit 255
case "\$*" in *send-keys*) once drop && exit 255 ;; esac
cd "$RH" || exit 1
env -u TMUX HOME="$RH" TMUX_TMPDIR="$RTMUX" sh -c "\$*"; rc=\$?
case "\$*" in *send-keys*Enter*)
  once lose && exit 255
  once off && { : >"$WORK/down"; exit 255; }
  once kill && { kill -9 "\$(cat "$S/relay/log/relay.pid")"; exit 255; } ;;
esac
exit \$rc
STUB
# A prompt that opens while the line goes in, as in delivery-smoke.
cat >"$WORK/bin/tmux" <<STUB
#!/bin/sh
case "\$*" in "send-keys "*lane-F*" -l -- "*)
  "$RT" "\$@"; rc=\$?
  [ -e "$WORK/ask-before-enter" ] && rm -f "$WORK/ask-before-enter" && { printf '\033[2J\033[H'; cat "$WORK/stub/ask"; } >"\$("$RT" display-message -p -t "\$3" '#{pane_tty}')"
  exit \$rc ;;
esac
exec "$RT" "\$@"
STUB
cp "$(command -v bash)" "$WORK/stub/claude"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$WORK/stub/claude" "$WORK/stub/claude.sh" >"$WORK/bin/claude"
cat >"$WORK/stub/ask" <<'STUB'
 Do you want to proceed?
 ❯ 1. Yes
   2. No
 esc to cancel · tab to amend
STUB
cat >"$WORK/stub/claude.sh" <<STUB
L="\$HOME/log-\$CC_PARALLEL_LANE"
echo "START \$(printf '%s ' "\$@" | grep -o '[A-Za-z0-9_-]*\.md' | head -n 1)" >>"\$L"
while IFS= read -r line; do
  case "\$line" in
    ask) clear; cat "$WORK/stub/ask"; IFS= read -r line; echo "ANSWER \$line" >>"\$L"; clear ;;
    apierr) clear; echo 'API Error: Connection lost' ;;
    /exit) echo END >>"\$L"; exit 0 ;;
    Your\ last*) clear; echo RESUMED >>"\$L" ;;
    *) printf 'IN %s\n' "\$line" >>"\$L" ;;
  esac
done
STUB
chmod +x "$WORK/bin/"*
export PATH="$WORK/bin:$PATH"

R="$WORK/repo"; git init -q -b main "$R"; git -C "$R" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
mkdir -p "$RH/lanes" "$XDG_CONFIG_HOME/cc-parallel"; git clone -q "$R" "$RH/lanes/e"; git clone -q "$R" "$RH/lanes/f"
cat >"$XDG_CONFIG_HOME/cc-parallel/config" <<CONF
REPO="$R"
LANES="A E F"
LANE_HOST_E="box"
LANE_DIR_E="$RH/lanes/e"
LANE_HOST_F="box"
LANE_DIR_F="$RH/lanes/f"
PROMPT_DIR="$P"
POLL=1
HOLD_MIN_FREE_MB=
API_RESUME_AFTER=1
CLAUDE_BIN="$WORK/bin/claude"
REMOTE_CLAUDE_BIN="$WORK/bin/claude"
RELAY_TEXT=\$'-n it\'s "čšž" \`x\` \$HOME \\\\ {sha8};\nand 日本 {file} whole'
CONF
t() { printf '# %s · a task\n' "$1" >"$P/$1.md"; }
sha() { { sha256sum "$P/$1.md" 2>/dev/null || shasum -a 256 "$P/$1.md"; } | cut -c1-8; }
got() { cat -- "$RH/log-$1" 2>/dev/null; }
n() { got "$1" | grep -c -- "$2"; }                    # LANE PATTERN -> how many lines
key() { rtmux send-keys -t "=parallel-lane-$1:" -l -- "$2"; rtmux send-keys -t "=parallel-lane-$1:" Enter; }   # as a person would
arm() { rm -f -- "${WORK:?}/$1.did"; : >"$WORK/$1"; }
did() { wait_for "[ -e '$WORK/$1.did' ]"; }           # the stand-in failed as told
sent() { wait_for "grep -q 'SENT $1-.*$2' '$LOG'"; }   # LANE WHAT
relay_gone() { wait_for "! kill -0 \"\$(cat '$S/relay/log/relay.pid')\" 2>/dev/null"; }
relay_again() { "$RT" kill-window -t "=parallel:relay" 2>/dev/null; "$CCP" up --no-restore >/dev/null 2>&1; }
for x in E1 E2 E3 F1 F2 F3 F4 N1 N2 N3 N4 N5 N6 N7 N8 N9; do t "$x"; done
"$CCP" init >/dev/null 2>&1; "$CCP" up >/dev/null; wait_for "[ -s '$S/relay/log/heartbeat' ]"

# 1. Launches.
arm lose-E; arm drop-F; "$CCP" queue E E1.md opus task >/dev/null; "$CCP" queue F F1.md opus task >/dev/null
check "a launch whose answer is lost: ssh failed after its Enter" did lose-E
check "a launch that never got there: ssh failed first" did drop-F
check "the first is filed as launched" sent E E1.md
check "the other goes out later" sent F F1.md
sleep 1; check "the first has started once" [ "$(got E)" = "START E1.md" ]
check "the other too" [ "$(got F)" = "START F1.md" ]

# 2. Notes to E, and /exit in F.
arm lose-E; arm lose-F; "$CCP" send E N1.md >/dev/null; "$CCP" queue F F2.md opus task --exit >/dev/null
check "a note whose answer is lost" did lose-E
check "is filed as sent" sent E N1.md
check "/exit whose answer is lost ends the session, and the next one starts" wait_for '[ "$(got F | tail -n 1)" = "START F2.md" ]'
sleep 2; check "the note arrived once" [ "$(n E N1.md)" = 1 ]
check "whole: quotes, unicode, a leading dash and a line break as they are" [ "$(got E | tail -n 2)" = "IN -n it's \"čšž\" \`x\` \$HOME \\ $(sha N1);
IN and 日本 N1.md whole" ]
check "and /exit was typed once" [ "$(n F END)" = 1 ]
arm drop-E; "$CCP" send E N2.md >/dev/null; did drop-E
check "a note that never got there is held, and says why" wait_for "grep -q 'HOLD E-.*ssh to box failed while typing' '$LOG'" 8
arm drop-F; "$CCP" queue F F3.md opus task --exit >/dev/null; "$CCP" send F N7.md >/dev/null
check "the note arrives later" wait_for '[ "$(n E N2.md)" -ge 1 ]'
did drop-F; check "/exit that never got there is typed later" wait_for '[ "$(n F "START F3.md")" = 1 ]'
check "a note queued behind it is for the session the launch starts" wait_for '[ "$(got F | tail -n 3 | sed -n "1p;3p" | tr "\n" " ")" = "START F3.md IN and 日本 N7.md whole " ]'
check "the first note arrived once" [ "$(n E N2.md)" = 1 ]
check "and /exit was typed once" [ "$(n F END)" = 2 ]
arm off-E; "$CCP" send E N3.md >/dev/null; did off-E; sleep 2
check "with the host out of reach after a lost answer the note waits" bash -c "ls '$IN' | grep -q '^E-.*-relay.txt'"
rm -f "$WORK/down"; check "and is filed when the host is back" sent E N3.md
check "typed once" [ "$(n E N3.md)" = 1 ]

# 3. The same note twice on purpose; and a prompt on the remote screen, in F.
arm lose-E; "$CCP" send E N4.md >/dev/null; "$CCP" send E N4.md >/dev/null
key F ask; wait_for "rtmux capture-pane -p -t =parallel-lane-F: | grep -q 'Do you want'"; "$CCP" send F N8.md >/dev/null
check "the same note sent twice arrives twice, though an answer is lost" wait_for '[ "$(n E N4.md)" -ge 2 ] && ! ls "$IN" | grep -q ^E-'
check "a permission prompt on the host holds the note" wait_for "grep -q 'HOLD F-.*lane F is asking something' '$LOG'"
sleep 2; check "nothing answered it" [ "$(n F ANSWER)" = 0 ]
check "nothing arrived three times" [ "$(n E N4.md)" = 2 ]
key F "2 by hand"; check "answered by hand, the note arrives" wait_for '[ "$(n F N8.md)" = 1 ]'
: >"$WORK/ask-before-enter"; "$CCP" send F N9.md >/dev/null
f=E-20260101T000000-01-relay.txt
for _ in 1 2; do echo "N5.md $(sha N5)" >"$WORK/note"; mv "$WORK/note" "$IN/$f"; wait_for "[ ! -e '$IN/$f' ]"; sleep 1.1; done
check "an inbox name used a second time is a second note" [ "$(n E N5.md)" = 2 ]
check "a prompt that opens while the note goes in gets no Enter" wait_for "grep 'F-.*-relay.txt' '$LOG' | tail -n 1 | grep -q 'HOLD F-.*lane F is asking something'"
check "the note did not go in" [ "$(n F N9.md)" = 0 ]
printf '\033[2J\033[H' >"$(rtmux display-message -p -t =parallel-lane-F: '#{pane_tty}')"
check "once the prompt is gone it arrives" wait_for '[ "$(n F N9.md)" = 1 ]'

# 4. The relay killed too.
arm kill-E; "$CCP" send E N6.md >/dev/null; did kill-E; relay_gone; relay_again
check "a relay killed as the answer is lost: the next one files the note" sent E N6.md
check "typed once" [ "$(n E N6.md)" = 1 ]
key F /exit; wait_for '[ "$(n F END)" = 3 ]'; sleep 1
arm kill-F; "$CCP" queue F F4.md opus task --exit >/dev/null; did kill-F; relay_gone; relay_again
check "... and the launch" sent F F4.md
sleep 1; check "which started once, and was not told to exit" [ "$(got F | tail -n 1) $(n F "START F4.md")" = "START F4.md 1" ]

# 5. The line that resumes a dropped API call, and what stays behind.
key E apierr; arm lose-E; echo "idle $(date +%s)" >"$RH/.local/state/cc-parallel-remote/parallel/status/E"
check "the resume line whose answer is lost" did lose-E
sleep 3; check "is typed once" [ "$(n E RESUMED)" = 1 ]
rtmux set-option -t =parallel-lane-E: @cc_said "$(seq 1 60 | tr '\n' ' ')"; "$CCP" send E N1.md >/dev/null
wait_for '[ "$(n E N1.md)" = 2 ]'; k="$(rtmux show-options -qv -t =parallel-lane-E: @cc_said)"
check "the host keeps the names of the last 40 lines, no more" bash -c "set -- $k; [ \$# = 40 ] && [ \"\$1\" = 22 ] && [[ \${40} == E-*-relay.txt-* ]]"
check "no marker is left behind" bash -c "sleep 1; ! ls -A '$IN' | grep -qE '^\.(typing|started)-'"

echo; echo "$pass passed, $fail failed"
[ "$fail" = 0 ] || { tail -n 60 "$LOG"; exit 1; }
