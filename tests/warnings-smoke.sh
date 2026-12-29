#!/usr/bin/env bash
# tests/warnings-smoke.sh: your phone hears before lanes break (docs/PHONE.md): the Claude sign-in about to end, reviews
# that keep failing, a lane's machine that is off while work waits. Each once, and a machine closed with nothing to do
# is no news. Stand-ins for claude (its `auth status --text`), ssh (every host is down) and the ntfy server.
# Needs git, python3 and curl. Run from the repo root: bash tests/warnings-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-wa.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$WORK/bin"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-80}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
PIDS=()
finish() { local p; for p in ${PIDS[@]+"${PIDS[@]}"}; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT
if ! command -v python3 >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then echo "skip warnings tests (needs python3 and curl)"; exit 0; fi

# claude: prints $WORK/auth for `auth status --text`, as 2.1.355 words it. ssh: no host answers.
printf '#!/bin/sh\n[ "$*" = "auth status --text" ] || exit 9\necho x >>"%s"\ncat "%s"\n' "$WORK/asked" "$WORK/auth" >"$WORK/bin/claude"
printf '#!/bin/sh\nexit 255\n' >"$WORK/bin/ssh"; chmod +x "$WORK/bin/claude" "$WORK/bin/ssh"
day() { python3 -I -c 'import sys, time; print(time.strftime(sys.argv[2], time.gmtime(time.time() + int(sys.argv[1]) * 86400)))' "$1" "$2"; }
auth() { # DAYS: the sign-in's latest end, that many days from now
  local e i; e="$(day "$1" %Y-%m-%d)"; i="$(day "$1" %Y-%m-%dT%H:%M:%S.000Z)"
  { echo "Login method: Claude Max account"; echo "Email: secret.person@example.com"
    if [ "$1" -lt 0 ]; then echo "Sign-in may have ended: between $(day $(($1 - 3)) %Y-%m-%d) and $e ($i)"
    elif [ "$1" -lt 3 ]; then echo "Sign-in ends: any day now, by $e ($i)"
    else echo "Sign-in ends: between $(day $(($1 - 3)) %Y-%m-%d) and $e ($i)"; fi; } >"$WORK/auth"; }

mem() { printf 'MemTotal: 32000000 kB\nMemAvailable: %s kB\nSwapTotal: 8000000 kB\nSwapFree: %s kB\n' "$1" "$2" >"$WORK/meminfo.new"; mv "$WORK/meminfo.new" "$WORK/meminfo"; }   # KB available, KB swap free
mem 20000000 8000000

R="$WORK/repo"; git init -q -b main "$R"; git -C "$R" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
"$CCP" init --repo "$R" --lanes 1 >/dev/null
C="$XDG_CONFIG_HOME/cc-parallel/config"
S="$WORK/state"; ST="$S/status"; LOG="$S/relay/log/relay.log"; mkdir -p "$ST" "$S/relay/inbox" "$S/relay/log" "$S/reviews" "$S/remote"
DP=$(( 10000 + $$ % 9000 )); NP=$(( DP + 1 ))
cat >>"$C" <<EOF
STATE_DIR="$S"
LANES="A K"
LANE_HOST_K="tom@secretmac"
LANE_DIR_K="/lanes/k"
SESSION=no-such-session
HOLD_FILE=
WAKE_CMD=
POLL=1
REVIEW=on
CLAUDE_BIN="$WORK/bin/claude"
SSH_BIN="$WORK/bin/ssh"
DASH=on
DASH_PORT=$DP
DASH_EVERY=1
DASH_CONTROLS=on
DASH_TOKEN_FILE="$WORK/dash.token"
NTFY_URL="http://127.0.0.1:$NP/parallel-smoke-topic-abcdef"
NTFY_DASH_URL="http://127.0.0.1:$DP/"
MEMINFO="$WORK/meminfo"
EOF
cat >"$WORK/ntfy-stub.py" <<'EOF'
import http.server, json, sys
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0); body = self.rfile.read(n).decode()
        with open(sys.argv[2], "a") as f: f.write(json.dumps([self.headers.get("Title", ""), self.headers.get("Actions", ""), body]) + "\n")
        self.send_response(200); self.send_header("Content-Length", "2"); self.end_headers(); self.wfile.write(b"{}")
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
EOF
export NL="$WORK/ntfy.log"; : >"$NL"
python3 -I "$WORK/ntfy-stub.py" "$NP" "$NL" & PIDS+=($!)
wait_for "curl -s -o /dev/null -d x http://127.0.0.1:$NP/warmup" 80; : >"$NL"
cnt() { grep -c -- "$1" "$NL"; }; export -f cnt
RP=""
relay() { "$CCP" relay >/dev/null 2>&1 & RP=$!; PIDS+=("$RP"); }
stop() { kill "$RP" 2>/dev/null; wait "$RP" 2>/dev/null; }
polls() { # three whole polls more, for what must not come
  local h last="" n=0; for _ in $(seq 1 100); do h="$(cat "$S/relay/log/heartbeat" 2>/dev/null)"; [ "$h" = "$last" ] || { last="$h"; n=$((n + 1)); }; [ "$n" -ge 5 ] && break; sleep 0.2; done; }
NOW=$(date +%s)
review() { printf '%s A 0123456789ab T%s %s 1 round\n' "$((NOW + $1))" "$1" "$2" >>"$S/reviews/log"; }

# Nothing wrong: the sign-in ends in 30 days, two reviews failed, K's machine is closed with nothing to do there.
auth 30; review 1 approve; review 2 error; review 3 error
HS="$S/remote/tom_secretmac.state"
echo "down $((NOW - 3600)) ssh could not reach it" >"$HS"
echo "ended $((NOW - 7200)) hook" >"$ST/K"
relay
check "signin: the relay asks Claude Code when the sign-in ends" wait_for "grep -q 'SIGNIN ends between' '$LOG'"
polls
check "a sign-in with weeks left, two failed reviews and a machine closed with nothing to do: no notification" test ! -s "$NL"
check "signin: it asked once, not each poll" test "$(grep -c x "$WORK/asked")" -eq 1
check "signin: status and doctor say when it ends" bash -c "'$CCP' status | grep -q '^signin: ends between $(day 27 %Y-%m-%d) and $(day 30 %Y-%m-%d)' && '$CCP' doctor 2>/dev/null | grep -q '^ok    the Claude sign-in: ends between'"

# The sign-in, stage by stage.
auth 5; "$CCP" signin check >/dev/null
check "signin: two days before the first date it can end, it is sent" wait_for "[ \"\$(cnt 'sign-in ends between $(day 2 %Y-%m-%d) and $(day 5 %Y-%m-%d)')\" = 1 ]"
"$CCP" signin check >/dev/null; polls
check "signin: ... once" test "$(cnt 'Claude sign-in"')" -eq 1
check "signin: the dash's Needs you box has it" wait_for "grep -q 'class=\"k-signin\"' '$S/dash/index.html'"
auth 1; "$CCP" signin check >/dev/null
check "signin: any day now is sent" wait_for "[ \"\$(cnt 'can end any time now')\" = 1 ]"
auth -1; "$CCP" signin check >/dev/null
check "signin: one that may have ended is sent" wait_for "[ \"\$(cnt 'may have ended')\" = 1 ]"
echo "Not logged in. Run claude auth login to authenticate." >"$WORK/auth"; "$CCP" signin check >/dev/null; polls
check "signin: one 'not logged in' is not believed yet" test "$(cnt 'is signed out')" -eq 0
"$CCP" signin check >/dev/null
check "signin: the second is sent" wait_for "[ \"\$(cnt 'is signed out')\" = 1 ]"
check "signin: doctor warns" bash -c "'$CCP' doctor 2>/dev/null | grep -q '^warn  Claude Code is signed out'"
auth 30; "$CCP" signin check >/dev/null; N="$(grep -c '' "$NL")"; polls
check "signin: signed in again, it goes quiet" bash -c "[ \"\$(grep -c '' '$NL')\" = $N ] && '$CCP' doctor 2>/dev/null | grep -q '^ok    the Claude sign-in: ends between'"
: >"$WORK/auth"; "$CCP" signin check >/dev/null 2>&1
check "signin: no answer leaves what was known" bash -c "'$CCP' signin | grep -q 'ends between'"
rm -f "$S/signin"; echo "Not logged in." >"$WORK/auth"; "$CCP" signin check >/dev/null 2>&1; "$CCP" signin check >/dev/null 2>&1
check "signin: a machine never seen signed in (an API key) is no news" test ! -e "$S/signin"
check "signin: the account is neither kept, logged nor sent" bash -c "! grep -rq 'secret.person' '$S' '$NL'"

# Reviews: the third failure in a row, then more of the same, then one that works and three more.
review 4 error
check "reviews: the third failure in a row is sent" wait_for "[ \"\$(cnt 'reviews keep failing')\" = 1 ]"
review 5 error; review 6 error; polls
check "reviews: ... once for the whole run of failures" test "$(cnt 'reviews keep failing')" -eq 1
review 7 approve; polls; review 8 error; review 9 error; review 10 error
check "reviews: a new run of failures is sent again" wait_for "[ \"\$(cnt 'reviews keep failing')\" = 2 ]"

# K's machine: a launch is queued for it, so now its being off matters.
queue_k() { printf 't9.md opus task 12345678\n' >"$S/relay/inbox/K-20261218T000000-00-launch.txt"; touch -t 202601010000 "$S/relay/inbox/K-20261218T000000-00-launch.txt"; }
queue_k
check "offline: with a launch waiting for it, the machine is sent" wait_for "[ \"\$(cnt 'lane K is offline')\" = 1 ]"
check "offline: with a button to pause the lane, and no host name" bash -c "grep 'lane K is offline' '$NL' | grep -q 'Pause K' && ! grep -q secretmac '$NL'"
polls
check "offline: ... once, and not as a held launch too" bash -c "[ \"\$(cnt 'lane K is offline')\" = 1 ] && [ \"\$(cnt 'launches waiting')\" = 0 ]"
again() { stop; echo "down $1 ssh could not reach it" >"$HS"; relay; }   # EPOCH: an outage that began then
again $((NOW - 1800)); polls
check "offline: opened and closed again within 12 hours, it is not sent again" test "$(cnt 'lane K is offline')" -eq 1
for f in "$S"/ntfy/offline.*; do read -r _ k <"$f"; echo "$((NOW - 50000)) $k" >"$f"; done
"$CCP" pause K >/dev/null; again $((NOW - 1700)); polls
check "offline: a paused lane's machine is no news" test "$(cnt 'lane K is offline')" -eq 1
"$CCP" resume K >/dev/null
check "offline: resumed, a later outage is sent" wait_for "[ \"\$(cnt 'lane K is offline')\" = 2 ]"
rm -f "$S"/relay/inbox/*.txt "$S"/ntfy/offline.*; echo "working $NOW hook" >"$ST/K"; again "$(date +%s)"; polls
check "offline: a short outage is not sent, even mid-task" test "$(cnt 'lane K is offline')" -eq 2
again $((NOW - 1600))
check "offline: a longer one mid-task is" wait_for "[ \"\$(cnt 'lane K is offline')\" = 3 ]"

# Memory: swap nearly full and little RAM left, both at once.
mem 14000000 1000; polls; mem 2000000 7000000; polls
check "memory: full swap with RAM to spare, or little RAM with swap to spare, is no news" test "$(cnt 'memory is nearly used up"')" -eq 0
mem 2000000 1000
check "memory: both at once are sent" wait_for "[ \"\$(cnt 'memory is nearly used up\"')\" = 1 ]"
check "memory: the dash's Needs you box has it" wait_for "grep -q 'class=\"k-memory\"' '$S/dash/index.html'"
mem 20000000 8000000; polls; mem 2000000 1000; polls
check "memory: back within 12 hours, it is not sent again" test "$(cnt 'memory is nearly used up"')" -eq 1
echo "$((NOW - 50000))" >"$S/ntfy/memory.at"; mem 20000000 8000000; polls; mem 2000000 1000
check "memory: ... and after them it is" wait_for "[ \"\$(cnt 'memory is nearly used up\"')\" = 2 ]"
stop

# The launch guard: doctor says when many lanes run here without one.
check "memory: doctor is quiet with few lanes" bash -c "! '$CCP' doctor 2>/dev/null | grep -q 'HOLD_MIN_FREE_MB is not set'"
echo 'LANES="A B C D E K"' >>"$C"
check "memory: doctor warns with five lanes here and no HOLD_MIN_FREE_MB, and names a value" bash -c "'$CCP' doctor 2>/dev/null | grep -q '^warn  5 lanes run on this machine and HOLD_MIN_FREE_MB is not set.*HOLD_MIN_FREE_MB=7680)'"
echo 'HOLD_MIN_FREE_MB=4096' >>"$C"
check "memory: ... until it is set" bash -c "! '$CCP' doctor 2>/dev/null | grep -q 'HOLD_MIN_FREE_MB is not set'"

echo; echo "warnings smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
