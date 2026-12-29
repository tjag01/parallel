#!/usr/bin/env bash
# tests/update-smoke.sh: AUTO_UPDATE. A relay restarts itself into a newer installed cc-parallel, and with
# AUTO_UPDATE=pull fast-forwards its own checkout first, but never past a local change, a hold or a broken script.
# Needs tmux and git. Run from the repo root: bash tests/update-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-update.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpu.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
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
bump() { # VERSION [extra line]: a new upstream commit with that version
  sed_i "s/^VERSION=\"[^\"]*\"/VERSION=\"$1\"/" "$SRC/bin/cc-parallel"; [ -z "${2:-}" ] || printf '%s\n' "$2" >>"$SRC/bin/cc-parallel"
  G -C "$SRC" commit -qam "v$1"; git -C "$SRC" push -q origin main; }

R="$WORK/repo"; git init -q -b main "$R"; G -C "$R" commit -q --allow-empty -m init
"$CCP" init --repo "$R" --lanes 2 >/dev/null
CONF="$XDG_CONFIG_HOME/cc-parallel/config"
printf 'POLL=1\nCLAUDE_BIN=%q\nBUDGET_CHECK=100000\nAUTO_UPDATE="pull"\nAUTO_UPDATE_EVERY=0\nAUTO_UPDATE_CI="off"\nAUTO_UPDATE_WATCH=2\nHOLD_FILE=%q\n' \
  "$WORK/bin/claude" "$WORK/hold" >>"$CONF"
echo FREE >"$WORK/hold"
RL="$XDG_STATE_HOME/cc-parallel/relay/log/relay.log"
PIDF="$XDG_STATE_HOME/cc-parallel/relay/log/relay.pid"

"$CCP" up >/dev/null
check "the relay starts on the installed version" wait_for "grep -q 'START relay $V0 ' '$RL'"
check "doctor reports AUTO_UPDATE=pull" bash -c "'$CCP' doctor 2>/dev/null | grep -q 'ok    AUTO_UPDATE=pull'"
P0="$(cat "$PIDF")"

# Nothing newer upstream: nothing happens.
bump 0.0.1
sleep 3
check "an older upstream version is not pulled" test "$(git -C "$INST" rev-parse HEAD)" != "$(git -C "$UP" rev-parse main)"
check "nor logged" bash -c "! grep -q 'UPDATE' '$RL'"

# A hold keeps it waiting; FREE lets it through.
echo HOLD >"$WORK/hold"
bump 9.9.1
check "under a hold a newer version waits, and says why" wait_for "grep -q 'UPDATE v9.9.1 is upstream .*not pulled: machine hold' '$RL'"
check "the hold is logged once, not every poll" bash -c "sleep 3; test \$(grep -c 'UPDATE v9.9.1 is upstream' '$RL') -eq 1"
check "status says which version waits, and why" bash -c "'$CCP' status | grep -q '^update: v9.9.1 (.*) has waited .* to be pulled: machine hold'"
check "so does cc-parallel update" bash -c "'$CCP' update | grep -q '^waiting: .*v9.9.1 .*machine hold'"
check "a short wait is no warning in doctor" bash -c "! '$CCP' doctor 2>/dev/null | grep -q 'has waited'"
W="$XDG_STATE_HOME/cc-parallel/update/waiting"; w0="$(cut -d' ' -f1 "$W")"; sleep 2
check "the wait is counted from when it began" test "$(cut -d' ' -f1 "$W")" = "$w0"
echo FREE >"$WORK/hold"
check "once free, the relay pulls the newer version" wait_for "grep -q 'UPDATE pulled v9.9.1 ' '$RL'"
check "the checkout is fast-forwarded to it" test "$(git -C "$INST" rev-parse HEAD)" = "$(git -C "$UP" rev-parse main)"
check "the relay restarts into it" wait_for "grep -q 'START relay 9.9.1 ' '$RL'"
check "the restart says what it did" grep -q "UPDATE relay v$V0 -> v9.9.1: restarting" "$RL"
check "it is the same process, in the same window (exec)" test "$(cat "$PIDF")" = "$P0"
check "relay.version names the new version" test "$(cat "$XDG_STATE_HOME/cc-parallel/relay/log/relay.version")" = 9.9.1
check "and status no longer says it waits" bash -c "[ ! -e '$W' ] && ! '$CCP' status | grep -q '^update:'"
HB="$XDG_STATE_HOME/cc-parallel/relay/log/heartbeat"; hb0="$(cat "$HB")"
check "the relay keeps polling after the restart" wait_for "[ \"\$(cat '$HB')\" != '$hb0' ]"

# A local change in the checkout: never pulled over.
printf '# mine\n' >>"$INST/bin/cc-parallel"
bump 9.9.2
check "a checkout with local changes is not pulled, and says why" wait_for "grep -q 'UPDATE v9.9.2 is upstream .*not pulled: .* has local changes' '$RL'"
git -C "$INST" checkout -q -- bin/cc-parallel
check "once clean, it is pulled" wait_for "grep -q 'UPDATE pulled v9.9.2 ' '$RL'"
check "and the relay restarts into it" wait_for "grep -q 'START relay 9.9.2 ' '$RL'"

# A newer version that does not even parse is never pulled.
bump 9.9.3 'if then fi ('
check "a newer upstream script that does not parse is not pulled" wait_for "grep -q 'UPDATE v9.9.3 is upstream .*not pulled: it does not run here' '$RL'"
check "the checkout stays where it was" test "$(git -C "$INST" rev-parse HEAD)" = "$(git -C "$UP" rev-parse main~1)"
check "the relay stays on its version" bash -c "! grep -q 'START relay 9.9.3' '$RL'"

# AUTO_UPDATE=restart: no fetching, but a newer installed script (here, pulled by hand) is picked up.
sed_i 's/^AUTO_UPDATE="pull"/AUTO_UPDATE="restart"/' "$CONF"
git -C "$INST" reset -q --hard "$(git -C "$UP" rev-parse main~1)"
kill "$(cat "$PIDF")"; sleep 1
# What a hung or failed GitHub check looks like (the relay is down, so the note stays as written here).
sed_i 's/^AUTO_UPDATE="restart"/AUTO_UPDATE="pull"/' "$CONF"
printf '%s 9.9.8 0123456789ab its CI is failure (windows-wsl)\n' "$(date +%s)" >"$W"
check "a failed check on the new version: status names it and says what to do" bash -c "'$CCP' status | grep -q '^update: v9.9.8 (01234567) .*failure (windows-wsl). Re-run that check'"
check "doctor warns about it" bash -c "'$CCP' doctor 2>/dev/null | grep -q '^warn .*v9.9.8 .*windows-wsl'"
check "the dash shows it in red" bash -c "'$CCP' dash render >/dev/null 2>&1; grep -q 'update: <span class=.bad.>v9.9.8 .*windows-wsl' '$XDG_STATE_HOME/cc-parallel/dash/index.html'"
printf '%s 9.9.8 0123456789ab its CI is pending (windows-wsl)\n' "$(( $(date +%s) - 4000 ))" >"$W"
check "checks still running after an hour: doctor warns" bash -c "'$CCP' doctor 2>/dev/null | grep -q '^warn .*v9.9.8 .*pending (windows-wsl)'"
printf '%s 9.9.1 0123456789ab its CI is failure (linux)\n' "$(date +%s)" >"$W"
check "a note on a version no newer than the installed one is not shown" bash -c "! '$CCP' status | grep -q '^update:'"
mv -f -- "$W" "$WORK/old-note"; sed_i 's/^AUTO_UPDATE="pull"/AUTO_UPDATE="restart"/' "$CONF"
"$CCP" up >/dev/null
check "a relay restarted by hand starts on the checkout's version" wait_for "[ \$(grep -c 'START relay 9.9.2 ' '$RL') -ge 2 ]"
sed_i '$d' "$SRC/bin/cc-parallel"   # the broken line goes again
bump 9.9.4
sleep 3
check "AUTO_UPDATE=restart does not pull" bash -c "! grep -q 'UPDATE pulled v9.9.4' '$RL'"
git -C "$INST" fetch -q; git -C "$INST" merge -q --ff-only origin/main
check "AUTO_UPDATE=restart picks up a version pulled by hand" wait_for "grep -q 'START relay 9.9.4 ' '$RL'"

# AUTO_UPDATE=off: an install is left alone.
sed_i 's/^AUTO_UPDATE="restart"/AUTO_UPDATE="off"/' "$CONF"
kill "$(cat "$PIDF")"; sleep 1; "$CCP" up >/dev/null
check "the relay is back up" wait_for "[ \$(grep -c 'START relay 9.9.4 ' '$RL') -ge 2 ]"
bump 9.9.5; git -C "$INST" fetch -q; git -C "$INST" merge -q --ff-only origin/main
sleep 3
check "AUTO_UPDATE=off leaves the relay on its version" bash -c "! grep -q 'START relay 9.9.5' '$RL'"
check "doctor reports AUTO_UPDATE is off" bash -c "'$CCP' doctor 2>/dev/null | grep -q 'AUTO_UPDATE is off'"

echo "update-smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
