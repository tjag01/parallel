#!/usr/bin/env bash
# tests/disk-smoke.sh: a disk that fills while cleanup can free nothing. The relay notes it once cleanup has run, names
# the lanes that hold the most, tells the dash and the phone once per episode, and with HOLD_MIN_FREE_GB holds launches
# until there is room again. df and du are stand-ins that read files here, so the machine's real disk plays no part.
# Needs tmux, git, python3 and curl. Run from the repo root: bash tests/disk-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-dk.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpdk.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }; export TMUX_TMPDIR
mkdir -p "$HOME/Downloads" "$WORK/bin"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-80}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
PIDS=()
finish() { local p; tmux kill-server 2>/dev/null; for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT
if ! command -v python3 >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then echo "skip disk tests (needs python3 and curl)"; exit 0; fi

R="$WORK/repo"; git init -q -b main "$R"; git -C "$R" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
"$CCP" init --repo "$R" --lanes 4 >/dev/null
C="$XDG_CONFIG_HOME/cc-parallel/config"
S="$WORK/state"; ST="$S/status"; LOG="$S/relay/log/relay.log"; mkdir -p "$ST" "$S/relay/inbox"
for l in b c d; do mkdir -p "$R-lanes/$l/target/debug"; done
cat >"$WORK/bin/df" <<EOS
#!/bin/sh
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/fake 2000000000 1 \$((\$(cat "$WORK/free") * 1048576)) 50% /"
EOS
cat >"$WORK/bin/du" <<EOS
#!/bin/sh
for d in "\$@"; do :; done
case "\$d" in */b) g=111 ;; */c) g=40 ;; */d) g=90 ;; *) g=0 ;; esac
printf '%s\t%s\n' "\$((g * 1048576))" "\$d"
EOS
chmod +x "$WORK/bin/df" "$WORK/bin/du"; export PATH="$WORK/bin:$PATH"
free() { echo "$1" >"$WORK/free.new" && mv "$WORK/free.new" "$WORK/free"; }
now="$(date +%s)"
for l in B C D; do printf 'working %s hook\n' "$now" >"$ST/$l"; done
NP=$(( 20000 + $$ % 20000 )); NL="$WORK/ntfy.log"; : >"$NL"
printf 'STATE_DIR=%q\nLANES="A B C D"\nSESSION=disk\nCLAUDE_BIN=true\nHOLD_FILE=\nWAKE_CMD=\nPOLL=1\nAUTO_UPDATE=off\n' "$S" >>"$C"
printf 'GC_GLOBS="target/debug"\nGC_MIN_FREE_GB=100\nGC_EVERY=4\nGC_TRIM=on\nHOLD_MIN_FREE_GB=25\nHOLD_COOLDOWN=2\nNTFY_URL=http://127.0.0.1:%s/disk-smoke-topic-abcdef\n' "$NP" >>"$C"
cat >"$WORK/ntfy-stub.py" <<'EOS'
import http.server, json, sys
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
        with open(sys.argv[2], "a") as f: f.write(json.dumps([self.headers.get("Title", ""), body]) + "\n")
        self.send_response(200); self.send_header("Content-Length", "2"); self.end_headers(); self.wfile.write(b"{}")
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
EOS
python3 -I "$WORK/ntfy-stub.py" "$NP" "$NL" & PIDS+=($!)
wait_for "curl -s -o /dev/null -d x http://127.0.0.1:$NP/warmup"; : >"$NL"
sent() { grep -c 'disk space is low"' "$NL"; }

free 500
tmux new-session -d -s disk -n A -c "$R" bash; for l in B C D; do tmux new-window -d -t disk: -n "$l" -c "$R-lanes/${l,,}" bash; done
"$CCP" relay >/dev/null 2>&1 & PIDS+=($!)
wait_for "grep -q 'START relay' '$LOG'"; sleep 2
check "room on the disk: no mark, and status says how much is free" bash -c "[ ! -e '$S/disk-low' ] && '$CCP' status | grep -q '^disk:   500 GB free (low under 100)'"

# Low, and every lane that holds a cache is working: cleanup runs and may take nothing.
free 62
wait_for "grep -q 'GC end' '$LOG'"; sleep 2
check "a trim that has just begun may still free enough: no warning yet" bash -c "grep -q 'TRIM start' '$LOG' && [ ! -e '$S/disk-low' ]"
OLD=$(( $(date +%s) - 600 )); touch -t "$(date -d "@$OLD" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$OLD" +%Y%m%d%H%M.%S)" "$S/relay/log/trim.at"
check "cleanup keeps every cache, and the relay then says the disk is low" wait_for "grep -q 'DISK LOW' '$LOG'" 160
check "... after cleanup ran" bash -c "[ \"\$(grep -n 'GC end' '$LOG' | head -n 1 | cut -d: -f1)\" -lt \"\$(grep -n 'DISK LOW' '$LOG' | head -n 1 | cut -d: -f1)\" ]"
check "... naming the lanes that hold the most, largest first, and what they are doing" \
  grep -q 'DISK LOW: .*62 GB free, under 100, and cleanup cannot free enough .*Most space: B 111 GB (working), D 90 GB (working), C 40 GB (working). New launches wait under 25 GB' "$LOG"
check "the phone hears it" wait_for "grep -q 'disk space is low\", .*B 111 GB (working)' '$NL'"
"$CCP" dash render >/dev/null 2>&1
check "the dash's Needs you box shows it" bash -c "grep -rq 'k-disk.*B 111 GB' '$S/dash'"
check "status shows it" bash -c "'$CCP' status | grep -q '^disk:   LOW, .*Most space: B 111 GB'"
check "over HOLD_MIN_FREE_GB, launches are not held for the disk" bash -c "! grep -q 'free disk under' '$LOG'"

# Worse: under HOLD_MIN_FREE_GB launches wait. It is the same episode, so the phone hears it no second time.
free 20
wait_for "grep -q 'MACHINE HOLD' '$LOG'"
printf 'x\n' >"$HOME/Downloads/t.md"; "$CCP" queue B t.md opus task >/dev/null
check "under HOLD_MIN_FREE_GB the queued launch waits, and says why" wait_for "grep -q 'HOLD B-.*machine busy (free disk under 25 GB)' '$LOG'"
check "the relay logs the hold with the reading" grep -q 'MACHINE HOLD: machine busy (free disk under 25 GB) .*free disk 20 GB' "$LOG"
check "doctor names the threshold and the reading" bash -c "'$CCP' doctor 2>/dev/null | grep -q 'HOLD_MIN_FREE_GB=25: this machine reads free disk 20 GB'"
free 105; sleep 10
check "just over the limit it stays low (no flapping), and is not sent again" bash -c "[ -e '$S/disk-low' ] && [ $(sent) -eq 1 ]"
check "the waiting launch then starts by itself" wait_for "grep -q 'SENT B-.*launched B t.md' '$LOG'"

# Room again: over. Low once more: a new episode, sent again.
free 300
check "with room again the warning ends" wait_for "[ ! -e '$S/disk-low' ] && grep -q 'DISK OK: 300 GB free' '$LOG'" 160
free 50
check "a new episode is sent again" wait_for "[ \"\$(grep -c 'disk space is low\"' '$NL')\" -eq 2 ]" 160

printf 'HOLD_MIN_FREE_GB=150\n' >>"$C"
check "doctor warns when launches would stop before cleanup starts" bash -c "'$CCP' doctor 2>/dev/null | grep -q '^warn  HOLD_MIN_FREE_GB (150) is not under GC_MIN_FREE_GB (100)'"

echo "disk-smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
