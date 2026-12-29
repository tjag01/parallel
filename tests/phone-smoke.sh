#!/usr/bin/env bash
# tests/phone-smoke.sh: Parallel from a phone. The dash's "Needs you" box and phone layout; ntfy notifications for what
# needs you (sent once each, with the token in a header and never in the log); their one-use buttons, which go through
# the dash to the relay like a dash button (pause, lift, release, let the next task start), and refuse a second tap, a
# made-up name and an expired one. A stand-in ntfy server records what it is sent.
# Needs git, python3 and curl. Run from the repo root: bash tests/phone-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-ph.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-80}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
PIDS=()
finish() { local p; for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT
if ! command -v python3 >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then echo "skip phone tests (needs python3 and curl)"; exit 0; fi

R="$WORK/repo"; git init -q -b main "$R"; git -C "$R" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
"$CCP" init --repo "$R" --lanes 3 >/dev/null
C="$XDG_CONFIG_HOME/cc-parallel/config"
S="$WORK/state"; ST="$S/status"; LOG="$S/relay/log/relay.log"; mkdir -p "$ST" "$S/relay/inbox"
DP=$(( 20000 + $$ % 20000 )); NP=$(( DP + 1 ))
TOPIC="parallel-smoke-topic-$$-abcdef"
printf 'tk_secret_ntfy_token\n' >"$WORK/ntfy.tok"; chmod 600 "$WORK/ntfy.tok"
printf 'STATE_DIR=%q\nLANES="A B C"\nSESSION=no-such-session\nHOLD_FILE=\nWAKE_CMD=\nPOLL=1\nSTOP_GLOB=STOP.md\n' "$S" >>"$C"
printf 'DASH=on\nDASH_PORT=%s\nDASH_EVERY=1\nDASH_CONTROLS=on\nDASH_TOKEN_FILE=%q\n' "$DP" "$WORK/dash.token" >>"$C"
printf 'NTFY_URL=http://127.0.0.1:%s/%s\nNTFY_TOKEN_FILE=%q\nNTFY_DASH_URL=http://127.0.0.1:%s/\nNTFY_HELD_MIN=0\n' "$NP" "$TOPIC" "$WORK/ntfy.tok" "$DP" >>"$C"
hc() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
LA="$R"   # lane A is the main checkout; STOP_GLOB looks under each lane's dir

# A stand-in ntfy server: one JSON line per request (path, headers, body).
cat >"$WORK/ntfy-stub.py" <<'EOF'
import http.server, json, sys
out = sys.argv[2]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0); body = self.rfile.read(n).decode()
        with open(out, "a") as f: f.write(json.dumps({"path": self.path, "headers": dict(self.headers), "body": body}) + "\n")
        self.send_response(200); self.send_header("Content-Length", "2"); self.end_headers(); self.wfile.write(b"{}")
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
EOF
NL="$WORK/ntfy.log"; : >"$NL"
python3 -I "$WORK/ntfy-stub.py" "$NP" "$NL" & PIDS+=($!)
wait_for "curl -s -o /dev/null -d x http://127.0.0.1:$NP/warmup" 80; : >"$NL"   # the stand-in is listening
nget() { python3 -I -c 'import json, sys
for l in open(sys.argv[1]):
    m = json.loads(l)
    if sys.argv[2] in m["headers"].get("Title", ""): print(m["headers"].get(sys.argv[3], "") if sys.argv[3] != "body" else m["body"])' "$NL" "$1" "$2"; }
ncount() { grep -c '' "$NL"; }
export -f nget ncount; export NL DP
act_url() { nget "$1" Actions | grep -o "http://127.0.0.1:$DP/act/[0-9a-f]*" | head -n 1; }   # TITLE: its first one-use button

# What needs you: A stopped (a STOP file newer than its launch), B waiting for 5 minutes, C capped by its own budget.
NOW=$(date +%s)
touch -d "@$((NOW - 600))" "$ST/A.code" 2>/dev/null || touch -t "$(date -r $((NOW - 600)) +%Y%m%d%H%M.%S)" "$ST/A.code"
echo "idle $NOW hook" >"$ST/A"; printf 'Opus · T7 parser\n' >"$ST/A.label"; echo "stop" >"$LA/STOP.md"
echo "waiting $((NOW - 300)) hook" >"$ST/B"
echo "working $NOW hook" >"$ST/C"; printf '%s lane over $5.00 (lane C)\n' "$NOW" >"$ST/C.capped"

"$CCP" dash render >/dev/null; DH="$S/dash/index.html"
check "dash: a Needs you box lists the stopped, waiting and capped lanes" bash -c "grep -q '<h2>Needs you · 3</h2>' '$DH' && grep -q 'lane A stopped: it needs a ruling (Opus · T7 parser)' '$DH' && grep -q 'lane B is waiting for you' '$DH' && grep -q 'lane C is capped' '$DH'"
check "dash: each comes with its control (pause, lift caps)" bash -c "grep -q 'value=\"pause\" class=\"\">Pause A' '$DH' && grep -q 'value=\"lift\" class=\"warn\">Lift caps' '$DH'"
check "dash: laid out for a phone (notch, thumb-sized buttons, one column)" bash -c "grep -q 'viewport-fit=cover' '$DH' && grep -q 'min-height: 44px' '$DH' && grep -q 'grid-template-columns: 1fr' '$DH' && grep -q 'name=\"theme-color\"' '$DH'"
check "dash: still no script on the page" bash -c "! grep -qi '<script' '$DH'"

"$CCP" relay >/dev/null 2>&1 & RP=$!; PIDS+=("$RP")
check "ntfy: the relay sends the three, once each" wait_for "[ \"\$(ncount)\" -ge 3 ]" 80
sleep 4
check "ntfy: ... and not again on later polls" test "$(ncount)" -eq 3
check "ntfy: titles say what needs you" bash -c "[ -n \"\$(nget 'lane A stopped' Title)\" ] && [ -n \"\$(nget 'lane B is waiting' Title)\" ] && [ -n \"\$(nget 'lane C capped' Title)\" ]"
check "ntfy: posted to the topic, the token as a bearer header" bash -c "grep -q '\"path\": \"/$TOPIC\"' '$NL' && [ \"\$(nget 'lane A stopped' Authorization)\" = 'Bearer tk_secret_ntfy_token' ]"
check "ntfy: a stop is high priority, with the task's label in the text" bash -c "[ \"\$(nget 'lane A stopped' Priority)\" = high ] && nget 'lane A stopped' body | grep -q 'T7 parser'"
check "ntfy: tapping the notification opens the dash" test "$(nget 'lane A stopped' Click)" = "http://127.0.0.1:$DP/"
check "ntfy: buttons: Open dash, and Pause A as a one-use link" bash -c "nget 'lane A stopped' Actions | grep -q 'view, Open dash, http://127.0.0.1:$DP/' && nget 'lane A stopped' Actions | grep -Eq 'http, Pause A, http://127.0.0.1:$DP/act/[0-9a-f]{36}, method=POST, clear=true'"
check "ntfy: the dash token is never in a notification" bash -c "! grep -qF \"\$(cat '$WORK/dash.token')\" '$NL'"
check "ntfy: the log names the host, never the topic or the token" bash -c "grep -q 'NTFY stop: sent to 127.0.0.1:$NP' '$LOG' && ! grep -qE '$TOPIC|tk_secret' '$LOG'"
check "ntfy: a button is a file only you can read" bash -c "[ -z \"\$(find '$S/ntfy/act' -type f -perm -004 -o -type f -perm -040)\" ] && [ \"\$(ls '$S/ntfy/act' | wc -l)\" -ge 3 ]"

U="$(act_url 'lane A stopped')"
check "ntfy button: a tap goes to the relay (202)" test "$(hc -X POST "$U")" = 202
check "ntfy button: the relay pauses lane A" wait_for "[ -f '$ST/A.paused' ] && grep -q 'CONTROL pause A (from the dash)' '$LOG'" 80
check "ntfy button: a second tap is refused (410)" test "$(hc -X POST "$U")" = 410
check "ntfy button: a made-up name is refused" bash -c "[ \"\$(curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:$DP/act/0123456789abcdef0123456789abcdef0123)\" = 410 ] && [ \"\$(curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:$DP/act/..%2Fdash.token)\" = 404 ]"
check "ntfy button: GET does nothing" test "$(hc "$U")" = 404
K=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; printf 'resume A %s\n' "$((NOW - 5))" >"$S/ntfy/act/$K"
check "ntfy button: an expired one is refused, and A stays paused" bash -c "[ \"\$(curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:$DP/act/$K)\" = 410 ] && sleep 2 && [ -f '$ST/A.paused' ]"
U="$(act_url 'lane C capped')"
check "ntfy button: Lift caps lifts lane C's caps" bash -c "[ \"\$(curl -s -o /dev/null -w '%{http_code}' -X POST '$U')\" = 202 ]"
check "ntfy button: ... through the relay" wait_for "[ ! -f '$ST/C.capped' ] && grep -q 'CONTROL lift C (from the dash)' '$LOG'" 80

"$CCP" hold "phone test" >/dev/null
check "ntfy: a hand hold is sent with Release launches" wait_for "nget 'held by hand' Actions | grep -q 'http, Release launches, '" 80
U="$(act_url 'held by hand')"
check "ntfy button: Release launches lifts the hand hold" bash -c "[ \"\$(curl -s -o /dev/null -w '%{http_code}' -X POST '$U')\" = 202 ]"
check "ntfy button: ... through the relay" wait_for "[ ! -f '$S/hold.hand' ] && grep -q 'CONTROL release (from the dash)' '$LOG'" 80

# The gate: lane B's finished work waits to land; the dash offers "Let next task start" (ungate), a bearer works too.
printf 'merge 0123456789abcdef\n' >"$ST/B.gate"
check "dash: a lane held by its gate shows Let next task start" wait_for "grep -q 'value=\"ungate\" class=\"warn\">Let next task start' '$DH'" 80
TK="$(cat "$WORK/dash.token")"
check "controls: ungate goes to the relay" test "$(hc -H "Authorization: Bearer $TK" -d action=ungate -d lane=B "http://127.0.0.1:$DP/control")" = 202
check "controls: ... which releases lane B's gate" wait_for "[ ! -f '$ST/B.gate' ] && grep -q 'GATE B: released (from the dash)' '$LOG'" 80

# A launch held long enough (NTFY_HELD_MIN=0 here) is sent once.
"$CCP" pause C >/dev/null; printf 't9.md opus task 12345678\n' >"$S/relay/inbox/C-20261218T000000-00-launch.txt"
check "ntfy: a held launch is sent, with why it waits" wait_for "nget 'launches waiting' body | grep -q 'lane C is paused'" 80

# A relay restart sends nothing it has sent already.
N0="$(ncount)"; kill "$RP"; wait "$RP" 2>/dev/null
"$CCP" relay >/dev/null 2>&1 & RP=$!; PIDS+=("$RP")
check "ntfy: a restarted relay is up" wait_for "[ \"\$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$DP/)\" = 200 ]" 80
sleep 4
check "ntfy: ... and sends nothing again" test "$(ncount)" -eq "$N0"

# ntfy is down: what could not be sent is sent again once it is back (after a minute).
kill "$RP"; wait "$RP" 2>/dev/null; rm -f "$LA/STOP.md"; "$CCP" release >/dev/null 2>&1; "$CCP" resume C >/dev/null; rm -f "$S"/relay/inbox/*.txt
printf 'NTFY_URL=http://127.0.0.1:%s/%s\n' "$((NP + 7))" "$TOPIC" >>"$C"
"$CCP" relay >/dev/null 2>&1 & RP=$!; PIDS+=("$RP")
echo "stop again" >"$LA/STOP.md"
check "ntfy down: the send fails and is logged" wait_for "grep -q 'NTFY stop: not sent to 127.0.0.1:$((NP + 7))' '$LOG'" 80
kill "$RP"; wait "$RP" 2>/dev/null
printf 'NTFY_URL=http://127.0.0.1:%s/%s\n' "$NP" "$TOPIC" >>"$C"; echo $(( $(date +%s) - 61 )) >"$S/ntfy/fail_at"; N1="$(ncount)"
"$CCP" relay >/dev/null 2>&1 & RP=$!; PIDS+=("$RP")
check "ntfy back: the failed one is sent" wait_for "[ \"\$(ncount)\" -gt $N1 ] && [ \"\$(nget 'lane A stopped' Title | wc -l)\" -ge 2 ]" 80

# The command and its lines.
check "ntfy: status names the host and the buttons, not the topic" bash -c "'$CCP' status | grep -q '^ntfy:   on, to 127.0.0.1:$NP .*buttons on, via http://127.0.0.1:$DP/' && ! '$CCP' status | grep -q '$TOPIC'"
check "ntfy test: sends one" bash -c "'$CCP' ntfy test | grep -q '^ntfy: sent to 127.0.0.1:$NP' && [ -n \"\$(nget 'test from' Title)\" ]"
check "ntfy: doctor checks the token file and the buttons" bash -c "'$CCP' doctor 2>/dev/null | grep -q '^ok    the ntfy token file can be read only by you' && '$CCP' doctor 2>/dev/null | grep -q '^ok    ntfy buttons go to http://127.0.0.1:$DP/'"
U="$(act_url 'lane B is waiting')"
check "ntfy revoke: every button stops working" bash -c "'$CCP' ntfy revoke | grep -q 'revoked' && [ \"\$(curl -s -o /dev/null -w '%{http_code}' -X POST '$U')\" = 410 ]"
kill "$RP"; wait "$RP" 2>/dev/null

# Without DASH_CONTROLS the notifications go with no button that changes anything.
printf 'DASH_CONTROLS=off\n' >>"$C"; : >"$NL"; rm -f "$S/ntfy/seen"
"$CCP" relay >/dev/null 2>&1 & RP=$!; PIDS+=("$RP")
check "ntfy: with controls off, still sent" wait_for "[ \"\$(ncount)\" -ge 1 ]" 80
check "ntfy: ... with no control button" bash -c "! grep -q '/act/' '$NL'"
check "ntfy: doctor says why there are no buttons" bash -c "'$CCP' doctor 2>/dev/null | grep -q 'NTFY_ACTIONS is on but DASH_CONTROLS is off'"
kill "$RP"; wait "$RP" 2>/dev/null

echo; echo "phone smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
