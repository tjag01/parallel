#!/usr/bin/env bash
# tests/slots-smoke.sh: build slots (BUILD_SLOTS): never more than N at once, oldest waiter first, free when the command
# ends however it ends, the memory gate, no second slot for a build inside one, SLOT_LOCKS shared with another tool's
# flock, and the hook that refuses a heavy command outside a slot. Needs git and tmux. Run: bash tests/slots-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-slots.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$WORK/bin"
unset TMUX CC_PARALLEL_LANE CC_PARALLEL_CONF CC_PARALLEL_SLOT
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-60}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
finish() { local p; for p in $(jobs -p); do kill "$p" 2>/dev/null; done; }
trap finish EXIT

R="$WORK/repo"; git init -q -b main "$R"; git -C "$R" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
"$CCP" init --repo "$R" --lanes 2 >/dev/null
CONF="$XDG_CONFIG_HOME/cc-parallel/config"; cp "$CONF" "$WORK/config.0"
S="$XDG_STATE_HOME/cc-parallel-slots"; MEM="$WORK/meminfo"
mem() { printf 'MemTotal: 32000000 kB\nMemAvailable: %s kB\n' "$1" >"$MEM.n"; mv "$MEM.n" "$MEM"; }
conf() { { cat "$WORK/config.0"; printf 'MEMINFO=%q\nSLOT_POLL=1\nSLOT_GAP=0\nCLAUDE_BIN=%q\n' "$MEM" "$WORK/bin/claude"; printf '%s\n' "$@"; } >"$CONF.n"; mv "$CONF.n" "$CONF"; }
mem 30000000

# Off: slot just runs the command, and nothing else changes.
conf
check "off: slot runs the command" test "$("$CCP" slot echo hi)" = hi
check "off: no slot directory is made" test ! -e "$S"
J_MAKE='{"session_id":"s","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"make test","description":"x"}}'
hook() { printf '%s' "$1" | CC_PARALLEL_LANE=A "$CCP" hook working 2>"$WORK/hook.err"; }
check "off: the hook lets make through" hook "$J_MAKE"

# A command that notes when it runs: $WORK/on/<name> exists meanwhile; ends when $WORK/go/<name> does.
mkdir -p "$WORK/on" "$WORK/go"
cat >"$WORK/bin/job" <<'JOB'
#!/bin/sh
: >"$W/on/$1"; echo "$1" >>"$W/order"; ls "$W/on" | wc -l | tr -d ' ' >>"$W/most"
while [ ! -e "$W/go/$1" ]; do sleep 0.1; done
rm -f "$W/on/$1"; exit "${2:-0}"
JOB
chmod +x "$WORK/bin/job"; export W="$WORK" PATH="$WORK/bin:$PATH"
on() { [ -e "$WORK/on/$1" ]; }
go() { : >"$WORK/go/$1"; }
start() { CC_PARALLEL_LANE="$1" "$CCP" slot job "${@:2}" 2>"$WORK/$2.err" & }

conf 'BUILD_SLOTS=2'
start A a1 7; PA1=$!; check "the first build starts" wait_for "on a1"
start B b1; check "the second starts too" wait_for "on b1"
start A a2; check "the third waits, and says why" wait_for "grep -q 'waiting for a free slot: 2 of 2 in use (lane A job a1' '$WORK/a2.err'"
start B b2; wait_for "[ \$(ls '$S' | grep -c '^wait-') -eq 2 ]"
sleep 1.5; check "it has not started" bash -c "[ ! -e '$WORK/on/a2' ]"
"$CCP" status >"$WORK/status" 2>/dev/null
check "status counts them" grep -q '^slots:  2 running, 2 waiting, 2 build slot(s)' "$WORK/status"
check "slots lists the waiters oldest first" bash -c "'$CCP' slots | grep waiting | tail -n 2 | head -n 1 | grep -q 'lane A job a2'"
go a1; wait "$PA1"; check "slot exits as the command did" test $? -eq 7
check "the oldest waiter gets the free slot" wait_for "on a2"
check "the younger one still waits" bash -c "[ ! -e '$WORK/on/b2' ]"
kill -9 "$(basename "$(grep -l 'job b1' "$S"/run-*)" | sed 's/run-//')"; rm -f "$WORK/on/b1"
check "a killed build frees its slot" wait_for "on b2"
go a2; go b2; wait_for "! on a2 && ! on b2"
check "never more than two at once" test "$(sort -n "$WORK/most" | tail -n 1)" -le 2
check "they ran in the order they asked" test "$(tr '\n' ' ' <"$WORK/order")" = "a1 b1 a2 b2 "
check "slots.log has one line per build, without values" test "$(wc -l <"$S/slots.log" | tr -d ' ')" -eq 4

# Eight at once on one slot: the lock holds under a race.
conf 'BUILD_SLOTS=1'; : >"$WORK/most"
for i in 1 2 3 4 5 6 7 8; do go "r$i"; start A "r$i"; done
check "eight that start together all finish" wait_for "[ \$(wc -l <'$WORK/most') -eq 8 ] && ! ls '$WORK/on' | grep -q ." 160
check "one at a time" test "$(sort -n "$WORK/most" | tail -n 1)" -eq 1

# A build inside a slot takes no second one; a waiter that is stopped leaves the line; env words and options.
check "a slot inside a slot runs at once" test "$(CC_PARALLEL_LANE=A "$CCP" slot "$CCP" slot echo in)" = in
start A h1; wait_for "on h1"; "$CCP" slot job h2 2>/dev/null & PH=$!
wait_for "ls '$S' | grep -q '^wait-'"; kill -TERM "$PH"; wait "$PH"; rc=$?
check "a stopped waiter exits 143" test "$rc" -eq 143
check "and leaves no ticket" bash -c "! ls '$S' | grep -q '^wait-'"
go h1; wait_for "! on h1"
check "slot takes NAME=value words" test "$("$CCP" slot X=5 sh -c 'echo $X')" = 5
check "slot --help is help, not a command" bash -c "'$CCP' slot --help | grep -q '^usage:'"
printf '#!/bin/sh\necho "own $*"\n' >"$WORK/bin/heavy-run"; chmod +x "$WORK/bin/heavy-run"
start A k1; wait_for "on k1"
check "a SLOT_SKIP program runs at once, though the slot is taken" test "$("$CCP" slot heavy-run make)" = "own make"
go k1; wait_for "! on k1"
S0="$(cat "$S/slots.log")"; "$CCP" slot env TOKEN=hunter2 sh -c true --password hunter2
check "values never reach slots.log" bash -c "! grep -q hunter2 '$S/slots.log'"
check "that build was logged" test "$S0" != "$(cat "$S/slots.log")"

# Memory: a third of the RAM by default.
mem 9000000; start A m1
check "too little memory: it waits and says so" wait_for "grep -q 'waiting for memory: 8789 MB available, a start needs 10416' '$WORK/m1.err'"
mem 30000000; check "it starts once there is room" wait_for "on m1"
conf 'BUILD_SLOTS=1' 'SLOT_EXTRA_FREE_MB=18000'; start B m2
check "SLOT_EXTRA_FREE_MB: one more with plenty free" wait_for "on m2"
go m1; go m2; wait_for "! on m1 && ! on m2"
conf 'BUILD_SLOTS=2' 'SLOT_GAP=600'; start A g1; wait_for "on g1"; start B g2
check "SLOT_GAP: a second start waits for the first to settle" wait_for "grep -q 'waiting for the last build to settle' '$WORK/g2.err'"
go g1; check "with nothing running it does not wait" wait_for "on g2"; go g2; wait_for "! on g2"

# SLOT_LOCKS: one limit shared with a tool that uses flock.
if command -v flock >/dev/null 2>&1; then
  L="$WORK/heavy.lock"; conf 'BUILD_SLOTS=2' "SLOT_LOCKS='$L ${L}2 ${L}3'"
  flock "$L" "$WORK/bin/job" x1 & flock "${L}2" "$WORK/bin/job" x2 & wait_for "on x1 && on x2"
  start A l1; check "the other tool's builds count" wait_for "grep -q 'waiting for a free slot' '$WORK/l1.err'"
  check "a build already in the other tool's slot runs at once" test "$(flock -o "${L}3" "$CCP" slot echo in)" = in
  go x2; check "it starts in the lock that came free" wait_for "on l1"
  check "and holds it, so the other tool waits" bash -c "! flock -n '${L}2' true"
  go l1; check "the lock is free after" wait_for "flock -n '${L}2' true"
  go x1; wait_for "! on x1"
  "$CCP" slot sh -c 'sleep 30 >/dev/null 2>&1 & exit 3'; rc=$?
  check "exit code kept with a lock" test "$rc" -eq 3
  check "a daemon left behind does not hold it" flock -n "$L" true
fi

# The hook.
conf 'BUILD_SLOTS=2'
J() { printf '{"session_id":"s","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"%s","description":"make it; cargo build"}}' "$1"; }
refused() { hook "$(J "$1")"; [ $? -eq 2 ] && grep -q ' slot' "$WORK/hook.err"; }
for c in 'make test' 'cd web && npm run build' 'cargo +nightly test -p x' 'RUSTFLAGS=\"-D warnings\" cargo clippy' 'timeout 600 cargo test 2>&1 | tail' 'git add .\ncargo build'; do
  check "refused: $c" refused "$c"; done
for c in 'ls' 'cargo fmt' 'makewhatis' 'grep -rn \"cargo test\" .' "git commit -m 'fix; make test'" "cat > ci.sh <<'E'\\\\nmake\\\\nE" "$CCP slot make test" '/x/heavy-run cargo test'; do
  check "let through: $c" hook "$(J "$c")"; done
check "another tool's call is let through" hook "${J_MAKE/Bash/Write}"
conf 'BUILD_SLOTS=2' 'SLOT_ENFORCE=off'; check "SLOT_ENFORCE=off lets it through" hook "$J_MAKE"

# The kickoff, doctor.
printf '#!/bin/sh\nfor a; do :; done; printf "%%s" "$a" >"$W/kickoff"\n' >"$WORK/bin/claude"; chmod +x "$WORK/bin/claude"
printf '# T1\n' >"$HOME/Downloads/t1.md"
conf 'BUILD_SLOTS=2'; "$CCP" launch B t1.md opus task >/dev/null 2>&1
check "the kickoff tells the lane how to build" grep -q 'cc-parallel slot <command>' "$WORK/kickoff"
conf; "$CCP" launch B t1.md opus task >/dev/null 2>&1
check "off: the kickoff says nothing" bash -c "! grep -q 'slot <command>' '$WORK/kickoff'"
doc() { "$CCP" doctor >"$WORK/doctor" 2>/dev/null; grep -q "$1" "$WORK/doctor"; }
conf 'BUILD_SLOTS=2'; check "doctor: fine" doc '^ok .*build slots: 2 at once, a start needs 10416 MB'
conf 'BUILD_SLOTS=two'; check "doctor: a bad number fails" doc '^FAIL .*BUILD_SLOTS'
conf 'BUILD_SLOTS=2' 'SLOT_MIN_FREE_MB=64000'; check "doctor: more memory than there is fails" doc '^FAIL .*no build would ever start'

echo "slots-smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
