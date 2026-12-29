#!/usr/bin/env bash
# tests/rollback-smoke.sh: AUTO_UPDATE_ROLLBACK. A pulled version on which the relay dies, hangs or logs script errors
# is taken back, by a process that is not that relay, and is not pulled again; a version that works stays.
# Needs tmux and git. Run from the repo root: bash tests/rollback-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-rollback.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpr.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$WORK/bin"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-60}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
sed_i() { local f="${*: -1}"; sed "${@:1:$#-1}" "$f" >"$f.new" && cat "$f.new" >"$f" && rm -f "$f.new"; }   # keeps the file's mode
finish() { tmux kill-server 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT
G() { git -c user.email=t@example.com -c user.name=t "$@"; }
V0="$(sed -n 's/^VERSION="\([^"]*\)".*/\1/p' "$ROOT/bin/cc-parallel" | head -n 1)"

# A stub claude that only waits, so `up` has something to start.
printf '#!/bin/sh\nwhile read -r l; do :; done\n' >"$WORK/bin/claude"; chmod +x "$WORK/bin/claude"
export PATH="$WORK/bin:$PATH"

# The upstream (a bare repo) and the install: a clone of it, as ~/projects/parallel is of GitHub.
UP="$WORK/upstream.git"; SRC="$WORK/src"; INST="$WORK/parallel"
git init -q -b main "$SRC"; mkdir -p "$SRC/bin"; cp "$ROOT/bin/cc-parallel" "$SRC/bin/"; G -C "$SRC" add -A; G -C "$SRC" commit -q -m v0
git clone -q --bare "$SRC" "$UP"; git -C "$SRC" remote add origin "$UP"; git -C "$SRC" fetch -q origin
git clone -q "$UP" "$INST"
CCP="$INST/bin/cc-parallel"
POLL_END='    now >"$RELAY/log/heartbeat"'
bump() { # VERSION [CODE [ANCHOR]]: a new upstream commit with that version; CODE goes before the line ANCHOR (the end of a poll)
  CODE="${2:-}" ANCHOR="${3:-$POLL_END}" awk -v v="$1" '/^VERSION="/ { print "VERSION=\"" v "\""; next }
    ENVIRON["CODE"] != "" && $0 == ENVIRON["ANCHOR"] { print ENVIRON["CODE"] } { print }' "$ROOT/bin/cc-parallel" >"$SRC/bin/cc-parallel"
  G -C "$SRC" commit -qam "v$1"; git -C "$SRC" push -q origin main; }

R="$WORK/repo"; git init -q -b main "$R"; G -C "$R" commit -q --allow-empty -m init
"$CCP" init --repo "$R" --lanes 2 >/dev/null
CONF="$XDG_CONFIG_HOME/cc-parallel/config"
cat >>"$CONF" <<EOF2
POLL=1
CLAUDE_BIN="$WORK/bin/claude"
BUDGET_CHECK=100000
AUTO_UPDATE="pull"
AUTO_UPDATE_EVERY=0
AUTO_UPDATE_CI="off"
AUTO_UPDATE_WATCH=5
AUTO_UPDATE_STALL=12
WAKE_CMD='cat "\$WAKE_EVENTS_FILE" >>"$WORK/woken"'
WAKE_BATCH_SLEEP=1
WAKE_URGENT_SLEEP=1
ON_CHANGE='[ "\$EVENT" != rollback ] || echo rollback >>"$WORK/changed"'
EOF2
ST="$XDG_STATE_HOME/cc-parallel"; RL="$ST/relay/log/relay.log"; PIDF="$ST/relay/log/relay.pid"
head_is() { [ "$(git -C "$INST" rev-parse HEAD)" = "$1" ]; }

"$CCP" up >/dev/null
check "the relay starts on the installed version" wait_for "grep -qs 'START relay $V0 ' '$RL'"
[ "$fail" -eq 0 ] || exit 1
check "doctor says a pulled version is watched" bash -c "'$CCP' doctor 2>/dev/null | grep -q 'ok    a pulled version is watched for 5s'"
C0="$(git -C "$INST" rev-parse HEAD)"
SESS="$(tmux list-sessions -F '#{session_name}' | head -n 1)"
relay_windows() { tmux list-windows -t "=$SESS" -F '#{window_name}' | grep -c '^relay$'; }

# 1. The relay dies on the new version (killed, so not a line of its own code runs any more).
bump 9.9.1 '    kill -9 $$'
check "a pulled version is watched" wait_for "grep -q 'UPDATE v9.9.1 is watched for 5s' '$RL'"
check "a relay that dies on it is noticed" wait_for "grep -q 'UPDATE v9.9.1 fails: the relay stopped' '$RL'" 80
check "the update is taken back" wait_for "grep -q 'UPDATE rolled back: v9.9.1 -> v$V0, the relay polls again' '$RL'" 80
check "the checkout is on the version before" head_is "$C0"
check "with nothing left changed in it" test -z "$(git -C "$INST" status --porcelain)"
check "the relay runs again" kill -0 "$(cat "$PIDF")"
check "on that version" test "$(cat "$ST/relay/log/relay.version")" = "$V0"
check "in the window it had" test "$(relay_windows)" = 1
check "the bad version is not pulled again, and says why" wait_for "grep -q 'UPDATE v9.9.1 is upstream .*not pulled: v9.9.1 was taken back here (the relay stopped' '$RL'"
sleep 2
check "it was pulled once" test "$(grep -c 'UPDATE pulled v9.9.1' "$RL")" = 1
check "status says so" bash -c "'$CCP' status 2>/dev/null | grep -q '^update: Parallel went back from v9.9.1 to v$V0: the relay stopped'"
check "doctor warns" bash -c "'$CCP' doctor 2>/dev/null | grep -q 'warn.*Parallel went back from v9.9.1'"
check "the dash's Needs you box has it" bash -c "'$CCP' dash render >/dev/null 2>&1; grep -q 'k-rollback.*went back from v9.9.1' '$ST'/dash/*.html"
check "the supervisor is woken" wait_for "grep -qs ' - ROLLBACK ' '$WORK/woken'" 80
check "ON_CHANGE runs" grep -qx rollback "$WORK/changed"

# 2. A newer version that works is pulled over the bad one, and stays.
bump 9.9.2
check "a newer version is pulled" wait_for "grep -q 'UPDATE pulled v9.9.2 ' '$RL'"
bump 9.9.3 '    nosuchtool_ccp; nosuchtool_ccp; nosuchtool_ccp'   # three in one poll: a slow machine has few polls in 5 s
check "nothing else is pulled while it is watched" wait_for "grep -q 'UPDATE v9.9.3 is upstream .*not pulled: v9.9.2 was pulled .* still being watched' '$RL'"
check "a version without a fault stays" wait_for "grep -q 'UPDATE v9.9.2 stays: watched for' '$RL'" 80
check "and status no longer mentions the bad one" bash -c "! '$CCP' status 2>/dev/null | grep -q '^update: Parallel went back'"
C2="$(git -C "$UP" rev-parse main~1)"

# 3. The relay lives, but logs script errors on every poll.
check "a relay that logs script errors is noticed" wait_for "grep -q 'UPDATE v9.9.3 fails: the relay logs script errors (nosuchtool_ccp: command not found)' '$RL'" 80
check "and taken back" wait_for "grep -q 'UPDATE rolled back: v9.9.3 -> v9.9.2' '$RL'" 80
check "to the version before it" head_is "$C2"

# 4. The relay hangs in a poll.
bump 9.9.4 '    sleep 611'
check "a relay that hangs is noticed" wait_for "grep -q 'UPDATE v9.9.4 fails: the relay has not finished a poll for' '$RL'" 100
check "ended, and taken back" wait_for "grep -q 'UPDATE rolled back: v9.9.4 -> v9.9.2' '$RL'" 100

# 5. A version whose hooks fail never reaches the checkout: they run in every lane.
bump 9.9.5 '  nosuchhook_ccp' '  [ -n "$lane" ] || exit 0'
check "a version with a broken hook is not pulled" wait_for "grep -q 'UPDATE v9.9.5 is upstream .*not pulled: it does not run here' '$RL'"
check "the checkout did not move" head_is "$C2"

# 6. Two sessions on one checkout: one relay dies on the new version, the other is fine, and both go back.
C2CONF="$WORK/two/config"; mkdir -p "$WORK/two"; R2="$WORK/repo2"; git init -q -b main "$R2"; G -C "$R2" commit -q --allow-empty -m init
CC_PARALLEL_CONF="$C2CONF" "$CCP" init --repo "$R2" --lanes 1 >/dev/null
printf 'SESSION=two\nSTATE_DIR=%q\nPOLL=1\nCLAUDE_BIN=%q\nAUTO_UPDATE=restart\nAUTO_UPDATE_WATCH=5\nAUTO_UPDATE_STALL=12\n' "$WORK/two/state" "$WORK/bin/claude" >>"$C2CONF"
CC_PARALLEL_CONF="$C2CONF" "$CCP" up >/dev/null
RL2="$WORK/two/state/relay/log/relay.log"
check "a second session runs from the same checkout" wait_for "grep -q 'START relay 9.9.2 ' '$RL2'"
# The first relay dies once the second runs the new version. That can take a slow machine longer than the 5 s watch.
sed_i 's/^AUTO_UPDATE_WATCH=5$/AUTO_UPDATE_WATCH=30/' "$CONF"
bump 9.9.6 "    [ \"\$SESSION\" = two ] || ! grep -q 'START relay 9.9.6 ' '$RL2' || kill -9 \$\$"
check "it moves to the new version too" wait_for "grep -q 'START relay 9.9.6 ' '$RL2'"
check "the first session's relay dies there" wait_for "grep -q 'UPDATE rolled back: v9.9.6 -> v9.9.2' '$RL'" 100
check "the second session's relay follows the checkout back" wait_for "grep -q 'UPDATE v9.9.6 was taken back (the relay stopped .*: relay v9.9.6 -> v9.9.2' '$RL2'"
check "and runs there" wait_for "[ \"\$(cat '$WORK/two/state/relay/log/relay.version')\" = 9.9.2 ]"
CC_PARALLEL_CONF="$C2CONF" bash -c 'kill "$(cat "$0")"' "$WORK/two/state/relay/log/relay.pid"

# 7. A relay stopped by hand while it is watched is no fault.
sed_i 's/^AUTO_UPDATE_WATCH=30$/AUTO_UPDATE_WATCH=5/' "$CONF"
bump 9.9.7
check "the next version is pulled" wait_for "grep -q 'START relay 9.9.7 ' '$RL'"
kill "$(cat "$PIDF")"
check "a relay stopped by hand is left stopped" wait_for "grep -q 'UPDATE v9.9.7: the relay was stopped by hand' '$RL'" 80
check "on the version it had" bash -c "! grep -q 'UPDATE v9.9.7 fails' '$RL'"
"$CCP" up >/dev/null

# 8. By hand: back, and allowed again.
check "update names the last pull" bash -c "'$CCP' update | grep -q 'last pull: v9.9.2 -> v9.9.7'"
"$CCP" update rollback wrong colours >/dev/null
check "update rollback puts the checkout back" head_is "$C2"
check "the relay follows" wait_for "grep -q 'UPDATE v9.9.7 was taken back (by hand: wrong colours): relay v9.9.7 -> v9.9.2' '$RL'"
sleep 2
check "it is not pulled again" head_is "$C2"
"$CCP" update retry >/dev/null
check "until update retry allows it" wait_for "[ \$(grep -c 'UPDATE pulled v9.9.7' '$RL') = 2 ]"

# 9. Local changes are never thrown away: the version stays, and the log says it needs a person.
check "it stays" wait_for "grep -q 'UPDATE v9.9.7 stays: watched' '$RL'" 80
bump 9.9.8 '    kill -9 $$'
check "a last bad version is pulled" wait_for "grep -q 'UPDATE pulled v9.9.8 ' '$RL'"
echo '# mine' >>"$INST/bin/cc-parallel"
check "a checkout with local changes is not taken back, and asks for you" wait_for "grep -q 'WARN UPDATE Parallel v9.9.8 fails .*v9.9.8 is still installed' '$RL'" 320
check "the local change is still there" grep -qx '# mine' "$INST/bin/cc-parallel"

[ "$fail" -eq 0 ] || grep -h -E ' (UPDATE|START|EXIT|TERM|HUP|WARN) ' "$RL" "$RL2"   # what the relays saw, for a run nobody can look into
echo "rollback-smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
