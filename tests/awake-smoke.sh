#!/usr/bin/env bash
# tests/awake-smoke.sh: KEEP_AWAKE holds off sleep while lanes have work, only while plugged in, and lets go by itself.
# systemd-inhibit, loginctl, pmset and caffeinate are stand-ins, and the battery, charger and lid are files here, so the
# machine that runs this is never kept awake. Needs tmux and git. Run from the repo root: bash tests/awake-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-aw.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpaw.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }; export TMUX_TMPDIR
mkdir -p "$HOME/Downloads" "$WORK/bin" "$WORK/power/AC" "$WORK/power/BAT0" "$WORK/power/mouse" "$WORK/power/usbc" "$WORK/lid"
unset TMUX
MAC=""; [ "$(uname -s)" = Darwin ] && MAC=1
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-60}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
RP=""
finish() { rm -f "$WORK/state/awake/want"; [ -z "$RP" ] || kill "$RP" 2>/dev/null; tmux kill-server 2>/dev/null; sleep 1; }
trap 'finish; rm -rf "$WORK" "$TMUX_TMPDIR"' EXIT; [ -n "${KEEP:-}" ] && trap 'finish; echo kept $WORK' EXIT

R="$WORK/repo"; git init -q -b main "$R"; git -C "$R" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
"$CCP" init --repo "$R" --lanes 2 >/dev/null
C="$XDG_CONFIG_HOME/cc-parallel/config"
S="$WORK/state"; ST="$S/status"; LOG="$S/relay/log/relay.log"; mkdir -p "$ST" "$S/relay/inbox"

# The stand-ins note that the lock is held for as long as their command runs, as the real ones hold it.
cat >"$WORK/bin/systemd-inhibit" <<EOS
#!/usr/bin/env bash
[ "\$1" != --help ] || { echo " --no-ask-password"; exit 0; }
[ ! -e "$WORK/refuse" ] || { echo "Failed to inhibit: Access denied" >&2; exit 1; }
echo "\$*" >>"$WORK/inhibit.args"
while case "\$1" in -*) true ;; *) false ;; esac; do shift; done
echo x >>"$WORK/taken"; : >"$WORK/locked.\$\$"; "\$@"; rm -f "$WORK/locked.\$\$"
EOS
cp "$WORK/bin/systemd-inhibit" "$WORK/bin/caffeinate"
cat >"$WORK/bin/pmset" <<EOS
#!/bin/sh
if [ "\$(cat "$WORK/power/AC/online")" = 1 ]; then echo "Now drawing from 'AC Power'"; else echo "Now drawing from 'Battery Power'"; fi
printf ' -InternalBattery-0 (id=1)\t%s%%; discharging\n' "\$(cat "$WORK/power/BAT0/capacity")"
EOS
cat >"$WORK/bin/loginctl" <<EOS
#!/bin/sh
case "\$1" in show-user) echo 7 ;; *) echo "\$*" >>"$WORK/loginctl.args" ;; esac
EOS
printf '#!/bin/sh\necho true\n' >"$WORK/bin/gsettings"
chmod +x "$WORK"/bin/*; export PATH="$WORK/bin:$PATH" AWAKE_STEP=0.5
put() { printf '%s\n' "$2" >"$1.new" && mv "$1.new" "$1"; }
put "$WORK/power/AC/type" Mains; put "$WORK/power/AC/online" 1
put "$WORK/power/BAT0/type" Battery; put "$WORK/power/BAT0/capacity" 80; put "$WORK/power/BAT0/status" Discharging
put "$WORK/power/mouse/type" Battery; put "$WORK/power/mouse/scope" Device; put "$WORK/power/mouse/capacity" 3
put "$WORK/power/usbc/type" USB; put "$WORK/power/usbc/online" 1   # a phone charging from the laptop
put "$WORK/lid/state" "state:      open"
held() { compgen -G "$WORK/locked.*" >/dev/null; }
state() { printf '%s %s hook\n' "$2" "$(date +%s)" >"$ST/$1"; }
conf() { printf '%s\n' "$1" >>"$C"; }
relay() { "$CCP" relay >/dev/null 2>&1 & RP=$!; }
stop_relay() { kill "$RP"; wait "$RP" 2>/dev/null; }

printf 'STATE_DIR=%q\nLANES="A B"\nSESSION=awake\nCLAUDE_BIN=true\nHOLD_FILE=\nWAKE_CMD=\nPOLL=1\nAUTO_UPDATE=off\nPOWER_DIR=%q\nLID_GLOB=%q\n' "$S" "$WORK/power" "$WORK/lid/state" >>"$C"
tmux new-session -d -s awake -n A -c "$R" bash; tmux new-window -d -t awake: -n B -c "$R-lanes/b" bash

state A working; state B idle
relay; wait_for "grep -q 'START relay' '$LOG'"; sleep 3
check "off by default: a working lane keeps nothing awake" bash -c "[ ! -e '$S/awake' ] && ! ls '$WORK'/locked.* 2>/dev/null"
check "... and status does not mention it" bash -c "! '$CCP' status | grep -q '^awake:'"
stop_relay

conf 'KEEP_AWAKE=work'; conf 'KEEP_AWAKE_GRACE=4'
relay
check "work: a working lane keeps the machine awake" wait_for held
check "status says so, and why" bash -c "'$CCP' status | grep -q '^awake:  the machine is kept awake: lane A is working'"
if [ -z "$MAC" ]; then
  check "the lock is for the lid and idling, never for a sleep the person chooses" bash -c "grep -q -- '--what=handle-lid-switch:idle ' '$WORK/inhibit.args' && grep -q -- '--mode=block' '$WORK/inhibit.args'"
  check "it never asks for a password" grep -q -- '--no-ask-password' "$WORK/inhibit.args"
  sleep 2; check "the screen is not locked while the lid is open" test ! -e "$WORK/loginctl.args"
  put "$WORK/lid/state" "state:      closed"
  check "closing the lid locks the screen, and the machine stays awake" wait_for "grep -qx 'lock-session 7' '$WORK/loginctl.args' && held"
  sleep 3; check "... once" test "$(grep -c '' "$WORK/loginctl.args")" = 1
fi

# A relay that restarts (an update) must not let go in between: with the lid closed the machine would sleep at once.
stop_relay; sleep 2
check "a relay that restarts leaves the lock held" held
relay; sleep 3
check "... and the new relay goes on with the same one" bash -c "ls '$WORK'/locked.* >/dev/null && [ \$(grep -c '' '$WORK/taken') = 1 ]"

put "$WORK/power/AC/online" 0
check "unplugged: it lets go, so a closed lid sleeps as usual" wait_for "! held"
check "... and the log says why" wait_for "grep -q 'AWAKE the machine may sleep: not plugged in' '$LOG'"
[ -n "$MAC" ] || check "a USB-C port in use is not taken for the charger" bash -c "[ \$(cat '$WORK/power/usbc/online') = 1 ] && '$CCP' status | grep -q '^awake:  the machine may sleep: not plugged in'"
put "$WORK/power/AC/online" 1
check "plugged in again: awake again" wait_for held

state A idle; sleep 2
check "after the last work it stays awake for KEEP_AWAKE_GRACE" held
check "... and then lets go" wait_for "! held"
check "status says that nothing waits" bash -c "'$CCP' status | grep -q '^awake:  the machine may sleep: no lane works and nothing waits'"

state B working; printf 'x\n' >"$HOME/Downloads/t.md"; "$CCP" hold test >/dev/null; "$CCP" queue A t.md opus task >/dev/null; state B idle; sleep 7
check "work held by hand does not keep it awake" bash -c "! ls '$WORK'/locked.* 2>/dev/null"
rm -f "$S"/relay/inbox/*.txt; "$CCP" release >/dev/null

# A lane whose task is still open holds a queued follow-on: that is work.
"$CCP" queue A t.md opus task --after-done >/dev/null
check "a launch that waits in the inbox keeps it awake" wait_for held
rm -f "$S"/relay/inbox/*.txt
check "... until it is gone" wait_for "! held"

# On battery, only as far as KEEP_AWAKE_BATTERY.
stop_relay; conf 'KEEP_AWAKE=on'; conf 'KEEP_AWAKE_BATTERY=40'; put "$WORK/power/AC/online" 0; relay
check "on: awake with nothing to do, on battery above KEEP_AWAKE_BATTERY (a mouse's battery does not count)" wait_for held
put "$WORK/power/BAT0/capacity" 40
check "... and it lets go at that charge" wait_for "! held"
put "$WORK/power/AC/online" 1; wait_for held
kill -9 "$RP"; wait "$RP" 2>/dev/null
check "a relay that is gone for good does not keep the machine awake" wait_for "! held" 100

# The system says no.
: >"$WORK/refuse"; relay
check "a refusal is logged with its reason" wait_for "grep -q 'AWAKE cannot keep the machine awake: Failed to inhibit: Access denied' '$LOG'"
check "... and shown in status" bash -c "'$CCP' status | grep -q '^awake:  NOT kept awake, though KEEP_AWAKE=on: Failed to inhibit: Access denied'"
[ -n "$MAC" ] || check "doctor warns about it" bash -c "'$CCP' doctor 2>/dev/null | grep -q '^warn  KEEP_AWAKE: this user may not hold off sleep'"
check "doctor says that a restart is not covered without autostart" bash -c "'$CCP' doctor 2>/dev/null | grep -q '^warn  KEEP_AWAKE does not cover a restart'"
rm -f "$WORK/refuse"; stop_relay; conf 'KEEP_AWAKE=sometimes'
check "doctor names a value it cannot read" bash -c "'$CCP' doctor 2>/dev/null | grep -q \"^warn  KEEP_AWAKE is 'sometimes': read as off\""

echo "awake-smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
