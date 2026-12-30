#!/usr/bin/env bash
# tests/pace-smoke.sh: PACE=on. A lane's status line notes the account's 5-hour and weekly use and still shows the
# user's own status line; an idle session's old numbers never replace newer ones; near a limit the relay holds low,
# then normal launches, lets high ones through, and lets the held ones go when the limit resets; a low launch with a
# high one behind it on its lane goes; priorities come from the task's Priority line or PRIORITY_TAGS; pace lift; off
# by default. Needs tmux, git and python3. Run from the repo root: bash tests/pace-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-pc.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccppc.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$HOME/.claude" "$WORK/bin" "$WORK/stub"
unset TMUX CLAUDE_CONFIG_DIR
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-80}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
finish() { tmux kill-server 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT

# A stub claude: records its arguments, runs the status line its --settings names on $HOME/usage-<lane>.json, as Claude
# Code does after a reply, and keeps what it printed; /exit ends it.
cp "$(command -v bash)" "$WORK/stub/claude"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$WORK/stub/claude" "$WORK/stub/claude.sh" >"$WORK/bin/claude"; chmod +x "$WORK/bin/claude"
cat >"$WORK/stub/claude.sh" <<'STUB'
printf '%s\n' "$@" >"$HOME/args-$CC_PARALLEL_LANE"
while [ $# -gt 0 ]; do [ "$1" = --settings ] && printf '%s' "$2" >"$HOME/settings-$CC_PARALLEL_LANE"; shift; done
line="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("statusLine",{}).get("command",""))' "$HOME/settings-$CC_PARALLEL_LANE")"
[ -n "$line" ] && [ -f "$HOME/usage-$CC_PARALLEL_LANE.json" ] && sh -c "$line" <"$HOME/usage-$CC_PARALLEL_LANE.json" >"$HOME/line-$CC_PARALLEL_LANE"
while IFS= read -r line; do [ "$line" = /exit ] && exit 0; done
STUB
export PATH="$WORK/bin:$PATH"
R="$WORK/repo"; git init -q -b main "$R"; printf 'x\n' >"$R/f"
git -C "$R" add -A && git -C "$R" -c user.email=t@example.com -c user.name=t commit -q -m init
"$CCP" init --repo "$R" --lanes 4 >/dev/null
C="$XDG_CONFIG_HOME/cc-parallel/config"; P="$HOME/Downloads"
printf 'POLL=1\nCLAUDE_BIN=%q\nPRIORITY_TAGS="docs=low security=high"\n' "$WORK/bin/claude" >>"$C"
S="$XDG_STATE_HOME/cc-parallel"; LOG="$S/relay/log/relay.log"; U="$XDG_STATE_HOME/cc-parallel-usage"
NOW="$(date +%s)"
json() { # SESSION 5H% 5H-RESET WEEK% WEEK-RESET: what Claude Code gives a status line
  printf '{"session_id":"%s","model":{"display_name":"Opus"},"rate_limits":{"five_hour":{"used_percentage":%s,"resets_at":%s},"seven_day":{"resets_at":%s,"used_percentage":%s}}}' "$1" "$2" "$3" "$5" "$4"; }
line() { json "$@" | CC_PARALLEL_PACE="$U" "$CCP" statusline; }
set_use() { rm -rf "$U"; line set "$@"; }
low() { "$CCP" pace | grep '^limits:'; }
task() { printf '# %s · a task\n%s\n' "$1" "${2:-}" >"$P/$1.md"; }   # CODE [LINE]
log_has() { grep -q -- "$1" "$LOG" 2>/dev/null; }

# Off by default: no status line, nothing held.
check "off: no lane gets a status line" bash -c "'$CCP' pace | grep -q '^pacing is off'"
task O1; (cd "$R" && "$CCP" launch A O1.md opus task </dev/null >/dev/null 2>&1)
check "off: a launch's settings name no status line" bash -c "[ -s '$HOME/settings-A' ] && ! grep -q statusLine '$HOME/settings-A'"
printf 'PACE=on\n' >>"$C"

# The readings.
H=$((NOW + 9000)); W=$((NOW + 300000))
set_use 40 "$H" 20.5 "$W"
check "a status line's numbers are kept" bash -c "read -r u r _ <'$U/five_hour'; [ \"\$u \$r\" = '40 $H' ] && read -r u r _ <'$U/seven_day' && [ \"\$u \$r\" = '20.5 $W' ]"
line s2 55 "$H" 21 "$W"; line set 40 "$H" 20.5 "$W"
check "an idle session repeating old numbers changes nothing" bash -c "grep -q '^55 ' '$U/five_hour'"
line set 12 "$H" 22 "$W"
check "a session with new numbers counts, even lower ones (a limit reset early)" bash -c "grep -q '^12 ' '$U/five_hour'"
line s3 90 $((H - 18000)) 23 "$W"
check "numbers from an older window are left out" bash -c "grep -q '^12 ' '$U/five_hour' && grep -q '^23 ' '$U/seven_day'"
printf '{"session_id":"s9","model":{}}' | CC_PARALLEL_PACE="$U" "$CCP" statusline
check "no rate_limits (an API key): nothing changes" bash -c "grep -q '^12 ' '$U/five_hour' && [ ! -e '$U/sessions/s9' ]"

# The gate: low from 75 and normal from 90 while on course to run out; low from 90 whatever the pace; all from 100.
set_use 80 "$H" 20 "$W"; check "80% at half the window: low waits" bash -c "'$CCP' pace | grep -q 'low-priority launches wait'"
set_use 80 $((NOW + 900)) 20 "$W"; check "80% with 15 minutes left: on course to last, nothing waits" bash -c "'$CCP' pace | grep -q 'every launch goes'"
set_use 92 "$H" 20 "$W"; check "92% at half the window: only high goes" bash -c "'$CCP' pace | grep -q 'only high-priority launches go'"
set_use 92 $((NOW + 300)) 20 "$W"; check "92% with 5 minutes left: only low waits" bash -c "'$CCP' pace | grep -q 'low-priority launches wait'"
set_use 100 $((NOW + 300)) 20 "$W"; check "100%: everything waits" bash -c "'$CCP' pace | grep -q 'every launch waits'"
set_use 10 "$H" 80 "$W"; check "the weekly limit counts too" bash -c "'$CCP' pace | grep -q 'low-priority launches wait'"
set_use 99 "$H" 20 "$W"; printf '99 %s %s\n' $((NOW - 1)) $((NOW - 60)) >"$U/five_hour"; check "a window past its reset holds nothing" bash -c "'$CCP' pace | grep -q '5-hour has reset, no new reading yet, weekly 20% .*every launch goes'"

# The relay.
task L1 '**Priority:** low'; task N1; task D1 '**Tags:** docs'; task H1 'Priority: High'; task D2 $'**Tags:** docs\n**Priority:** high'
printf '{"statusLine":{"type":"command","command":"printf \\"mine \\"; grep -o Opus","padding":2}}' >"$HOME/.claude/settings.json"
set_use 80 "$H" 20 "$W"
json lane-b 81 "$H" 20 "$W" >"$HOME/usage-B.json"
"$CCP" up >/dev/null 2>&1; wait_for "log_has 'START relay'"
"$CCP" queue A L1.md opus task >/dev/null; "$CCP" queue B N1.md opus task >/dev/null; "$CCP" queue C D1.md opus task >/dev/null; "$CCP" queue D D2.md opus task >/dev/null
wait_for "log_has 'launched B N1.md'"; wait_for "log_has 'launched D D2.md'"; wait_for "log_has 'HOLD C-'"
check "near the limit a normal launch goes" log_has 'launched B N1.md'
check "... one whose Priority line says high goes, over its docs tag" log_has 'launched D D2.md'
check "... a low one waits, and says why" log_has 'HOLD A-.*paced: low priority, and the 5-hour Claude limit is running low; it resets'
check "... and one whose tag maps to low" log_has 'HOLD C-.*paced: low priority'
wait_for "[ -s '$HOME/line-B' ]"
check "a lane's status line is still the user's own" bash -c "[ \"\$(tr -d '\n' <'$HOME/line-B')\" = 'mine Opus' ] && grep -q '\"padding\": *2' '$HOME/settings-B'"
check "a launched lane reports the usage" bash -c "grep -q '^81 ' '$U/five_hour'"
check "the hooks are still there" bash -c "python3 -c 'import json,sys; assert \"Stop\" in json.load(open(sys.argv[1]))[\"hooks\"]' '$HOME/settings-B'"
check "status names the limits and what waits" bash -c "'$CCP' status | grep -q '^limits: 5-hour 81% used .*low-priority launches wait'"
check "pace lists the waiting launches" bash -c "'$CCP' pace | grep -q 'L1.md .*low .*paced: low'"
check "the relay logs the change once" bash -c "[ \$(grep -c ' PACE ' '$LOG') -eq 1 ]"
"$CCP" queue A H1.md opus task --after-done >/dev/null
check "a high launch behind a low one on its lane lets the low one go" wait_for "log_has 'launched A L1.md'"
check "doctor passes" bash -c "'$CCP' doctor | grep -q '^ok    pacing: 5-hour 81%'"
# Not set_use: it empties the folder first, and a poll in that moment sees no limit and lets the launch go.
printf '96 %s %s\n' $(( $(date +%s) + 8 )) "$(date +%s)" >"$U/.new" && mv -f "$U/.new" "$U/five_hour"
sleep 1; check "still held before the reset" bash -c "! grep -q 'launched C D1.md' '$LOG'"
check "the held launch goes by itself after the reset" wait_for "log_has 'launched C D1.md'"

# The shared task queue: a paced task stays in line, and tasks let sends it all the same.
set_use 80 $(( $(date +%s) + 9000 )) 20 "$W"; printf 'TASK_LANES="D"\n' >>"$C"
"$CCP" "done" D2 --lane D >/dev/null; task Q1 '**Tags:** docs'
tmux kill-window -t "=$(sed -n 's/^SESSION=//p' "$C" | tail -n 1 | tr -d '"'):relay"; sleep 1; "$CCP" up >/dev/null 2>&1   # the relay reads the config at its start
"$CCP" tasks add Q1.md >/dev/null
check "tasks: a paced task waits in the queue, with why" wait_for "log_has 'TASK Q1 waits: paced: low priority'"
"$CCP" tasks let Q1 >/dev/null
check "tasks let: it goes to a lane though its launch would be paced" wait_for "log_has 'launched D Q1.md'"

# Lift.
set_use 100 $(( $(date +%s) + 9000 )) 20 "$W"
task X1; "$CCP" pause B >/dev/null; "$CCP" pace lift >/dev/null
check "pace lift: nothing waits" bash -c "'$CCP' pace | grep -q 'lifted by hand, nothing waits'"
"$CCP" pace unlift >/dev/null; check "pace unlift: it applies again" bash -c "'$CCP' pace | grep -q 'every launch waits'"
printf 'PACE_LOW=lots\n' >>"$C"; check "doctor fails on a threshold that is not a number" bash -c "'$CCP' doctor | grep -q '^FAIL.*PACE_LOW'"
echo; echo "$pass passed, $fail failed"; [ "$fail" -eq 0 ]
