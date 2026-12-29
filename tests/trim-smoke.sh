#!/usr/bin/env bash
# tests/trim-smoke.sh: trim removes only the leftovers in cargo's incremental folders, also while a lane works, and never
# while a build holds cargo's lock. The folders are laid out as rustc does (s-<time>-<random>-<hash> and a .lock file
# beside it); the last part builds a real crate when cargo is installed. Run from the repo root: bash tests/trim-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-trim.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
REAL_HOME="$HOME"
export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
export CARGO_HOME="${CARGO_HOME:-$REAL_HOME/.cargo}" RUSTUP_HOME="${RUSTUP_HOME:-$REAL_HOME/.rustup}"
mkdir -p "$HOME/Downloads" "$XDG_CONFIG_HOME/cc-parallel"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
ago() { local e=$(( $(date +%s) - $1 )); date -d "@$e" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$e" +%Y%m%d%H%M.%S; }
wait_for() { for _ in $(seq 100); do eval "$1" && return 0; sleep 0.2; done; return 1; }
PIDS=""
finish() { for p in $PIDS; do kill "$p" 2>/dev/null; done; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT
HAVE_FLOCK=0; command -v flock >/dev/null 2>&1 && HAVE_FLOCK=1

R="$WORK/repo"; L="$R lanes"; ST="$XDG_STATE_HOME/cc-parallel/status"   # a space in the path on purpose
CFG="$XDG_CONFIG_HOME/cc-parallel/config"
printf 'REPO=%q\nWORKTREE_ROOT=%q\nLANES="A B C D"\nSESSION=no-such-session\nHOLD_FILE=\nWAKE_CMD=\nGC_TRIM_HOURS=24\nPOLL=1\n' "$R" "$L" >"$CFG"
mkdir -p "$R" "$ST"
session() { # DIR TIME RANDOM HASH: one session with a 1 MB file, and its lock file
  mkdir -p "$1/s-$2-$3-$4"; head -c 1048576 /dev/urandom >"$1/s-$2-$3-$4/x.o"; : >"$1/s-$2-$3.lock"
}
lane() { # LANE-LOWER: a profile folder with one crate: an old session, the newest, and a killed build's
  local p="$L/$1/target/debug"; mkdir -p "$p/deps" "$p/incremental"; : >"$p/.cargo-lock"; : >"$p/deps/libfoo.rlib"
  session "$p/incremental/foo-1a2b" hpbq28gbl8 aaaa hash1
  session "$p/incremental/foo-1a2b" hpbq39tc2t bbbb hash2
  session "$p/incremental/foo-1a2b" hpbq3axo4d cccc working
}
for l in b c d; do lane "$l"; printf 'waiting %s hook\n' "$(date +%s)" >"$ST/$(printf %s "$l" | tr '[:lower:]' '[:upper:]')"; done
B="$L/b/target/debug/incremental"
ln "$B/foo-1a2b/s-hpbq39tc2t-bbbb-hash2/x.o" "$B/foo-1a2b/s-hpbq28gbl8-aaaa-hash1/shared.o"   # rustc hard-links what it reuses
# A time one digit longer is later, whatever its text.
session "$B/wrap-3c4d" zzzzzzzzzz aaaa old; session "$B/wrap-3c4d" 10000000000 bbbb new
# Written two days ago: past GC_TRIM_HOURS, the whole crate folder goes.
session "$B/stale-5e6f" hpbq28gbl8 aaaa hash1; touch -t "$(ago 172800)" "$B/stale-5e6f/s-hpbq28gbl8-aaaa-hash1"
# Not cargo's: a folder called incremental with no .cargo-lock beside it.
mkdir -p "$L/b/src/incremental/foo-1a2b/s-1-2-3" "$L/b/src/incremental/foo-1a2b/s-2-2-3"
# A task's scratch folder: left alone, whatever is in it (GC_TRIM_SKIP).
X="$L/b/target/q1-scratch/clone/target/debug"; mkdir -p "$X"; : >"$X/.cargo-lock"
session "$X/incremental/foo-1a2b" hpbq28gbl8 aaaa hash1; session "$X/incremental/foo-1a2b" hpbq39tc2t bbbb hash2
# C: a build holds cargo's lock.
if [ "$HAVE_FLOCK" = 1 ]; then (exec 9<>"$L/c/target/debug/.cargo-lock"; flock 9; exec sleep 300) >/dev/null 2>&1 & CP=$!; PIDS="$PIDS $CP"
else printf 'working %s hook\n' "$(date +%s)" >"$ST/C"; fi
# D: its lane is working, but no build runs.
printf 'working %s hook\n' "$(date +%s)" >"$ST/D"
[ "$HAVE_FLOCK" = 1 ] || find "$L/b/target" -exec touch -t "$(ago 10800)" {} +   # without flock, only what gc's age check lets go
[ "$HAVE_FLOCK" = 1 ] || touch -t "$(ago 172800)" "$B/stale-5e6f/s-hpbq28gbl8-aaaa-hash1"
sleep 0.5

"$CCP" trim --dry-run >"$WORK/dry.out" 2>&1; cat "$WORK/dry.out"
check "dry run: names lane B's folder, three leftovers and one stale crate" grep -q "would free up to .* in $B (3 old session(s), 1 crate folder(s)" "$WORK/dry.out"
check "dry run: removes nothing" test -d "$B/foo-1a2b/s-hpbq28gbl8-aaaa-hash1"
"$CCP" trim >"$WORK/trim.out" 2>&1; cat "$WORK/trim.out"
check "the older session goes" test ! -e "$B/foo-1a2b/s-hpbq28gbl8-aaaa-hash1"
check "... with its lock file" test ! -e "$B/foo-1a2b/s-hpbq28gbl8-aaaa.lock"
check "a killed build's session goes" test ! -e "$B/foo-1a2b/s-hpbq3axo4d-cccc-working"
check "the newest finished session stays, hard-linked file and all" test -s "$B/foo-1a2b/s-hpbq39tc2t-bbbb-hash2/x.o"
check "... with its lock file" test -e "$B/foo-1a2b/s-hpbq39tc2t-bbbb.lock"
check "a longer time counts as later" bash -c "[ -d '$B/wrap-3c4d/s-10000000000-bbbb-new' ] && [ ! -e '$B/wrap-3c4d/s-zzzzzzzzzz-aaaa-old' ]"
check "a crate folder unused for GC_TRIM_HOURS goes" test ! -e "$B/stale-5e6f"
check "libraries and programs stay" test -e "$L/b/target/debug/deps/libfoo.rlib"
check "an incremental folder that is not cargo's stays" test -d "$L/b/src/incremental/foo-1a2b/s-1-2-3"
check "a task's scratch folder is never entered" test -d "$X/incremental/foo-1a2b/s-hpbq28gbl8-aaaa-hash1"
check "nothing goes while a build runs (C)" test -d "$L/c/target/debug/incremental/foo-1a2b/s-hpbq28gbl8-aaaa-hash1"
check "... and it says so" grep -q "skip $L/c/target/debug/incremental" "$WORK/trim.out"
if [ "$HAVE_FLOCK" = 1 ]; then
  check "a working lane with no build running is trimmed (D)" test ! -e "$L/d/target/debug/incremental/foo-1a2b/s-hpbq28gbl8-aaaa-hash1"
  check "trim lets go of cargo's lock" flock -n "$L/b/target/debug/.cargo-lock" true
else check "without flock, a working lane is left alone (D)" test -d "$L/d/target/debug/incremental/foo-1a2b/s-hpbq28gbl8-aaaa-hash1"; fi
check "no renamed-away leftovers" bash -c "! find '$L' -name '.cc-parallel-trim.*' | grep -q ."
mkdir -p "$L/b/target/debug/.cc-parallel-trim.abc123/x"
"$CCP" trim >/dev/null 2>&1
check "trim finishes what a stopped trim left" test ! -e "$L/b/target/debug/.cc-parallel-trim.abc123"
mkdir -p "$XDG_STATE_HOME/cc-parallel/trim.lock"; echo $$ >"$XDG_STATE_HOME/cc-parallel/trim.lock/pid"
check "one trim at a time" bash -c "'$CCP' trim | grep -q 'already running'"
echo 999999999 >"$XDG_STATE_HOME/cc-parallel/trim.lock/pid"; "$CCP" trim >/dev/null 2>&1
check "a dead trim's lock is taken over, then released" test ! -e "$XDG_STATE_HOME/cc-parallel/trim.lock"

# The relay: off by default, on with GC_TRIM=on. A low disk trims first and leaves whole caches for a later look.
RLOG="$XDG_STATE_HOME/cc-parallel/relay/log/relay.log"
session "$B/foo-1a2b" 1pbq28gbl8 dddd hash0
[ "$HAVE_FLOCK" = 1 ] || find "$L/b/target" -exec touch -t "$(ago 10800)" {} +
"$CCP" relay >"$WORK/relay.out" 2>&1 & RP=$!; PIDS="$PIDS $RP"
sleep 3
check "relay: no trim while GC_TRIM is off" test -d "$B/foo-1a2b/s-1pbq28gbl8-dddd-hash0"
kill -9 "$RP" 2>/dev/null; wait "$RP" 2>/dev/null
printf 'GC_TRIM=on\nGC_GLOBS="target/debug"\nGC_MIN_FREE_GB=99999999\nGC_MIN_AGE_MIN=0\n' >>"$CFG"
"$CCP" relay >"$WORK/relay.out" 2>&1 & RP=$!; PIDS="$PIDS $RP"
check "relay: GC_TRIM=on trims" wait_for "[ ! -e '$B/foo-1a2b/s-1pbq28gbl8-dddd-hash0' ]"
check "relay: with its result in the relay log" wait_for "grep -q 'trim: 1 folder(s)\|trim: . folder(s)' '$RLOG'"
check "relay: and a low disk has not cost the whole cache yet" bash -c "[ -d '$B' ] && ! grep -q 'GC start' '$RLOG'"
kill -9 "$RP" 2>/dev/null; wait "$RP" 2>/dev/null
if [ "$HAVE_FLOCK" = 1 ]; then   # C was building: it is tried again soon, long before the next GC_TRIM_EVERY
  C="$L/c/target/debug/incremental/foo-1a2b/s-hpbq28gbl8-aaaa-hash1"
  check "relay: the lane that was building is noted" grep -qx C "$XDG_STATE_HOME/cc-parallel/relay/log/trim.retry"
  CC_PARALLEL_TRIM_RETRY=1 "$CCP" relay >"$WORK/relay.out" 2>&1 & RP=$!; PIDS="$PIDS $RP"
  check "relay: and tried again" wait_for "grep -q 'TRIM start, again for C' '$RLOG'"
  check "relay: still skipped while it builds" test -d "$C"
  kill "$CP" 2>/dev/null; wait "$CP" 2>/dev/null
  check "relay: trimmed once its build is over" wait_for "[ ! -e '$C' ]"
  check "relay: and no longer noted" wait_for "[ ! -e '$XDG_STATE_HOME/cc-parallel/relay/log/trim.retry' ]"
  kill -9 "$RP" 2>/dev/null; wait "$RP" 2>/dev/null
fi
check "trim takes lane names, and refuses one that is not a lane" bash -c "'$CCP' trim --dry-run B >/dev/null && ! '$CCP' trim Z 2>/dev/null"

# A real crate: after a trim the build is still up to date, and the next change still compiles incrementally.
if [ "$HAVE_FLOCK" = 1 ] && command -v cargo >/dev/null 2>&1 && cargo --version >/dev/null 2>&1; then
  A="$R/crate"; mkdir -p "$A/src"
  printf '[package]\nname = "tiny"\nversion = "0.1.0"\nedition = "2021"\n[workspace]\n' >"$A/Cargo.toml"
  export CARGO_INCREMENTAL=1; unset RUSTC_WRAPPER CARGO_TARGET_DIR
  bld() { (cd "$A" && cargo build --offline 2>&1); }
  echo 'pub fn a() -> u32 { 1 }' >"$A/src/lib.rs"; bld >/dev/null; sleep 1
  echo 'pub fn b() -> u32 { 2 }' >>"$A/src/lib.rs"; bld >/dev/null
  I="$A/target/debug/incremental"; n0="$(find "$I" -type d -name 's-*' | grep -c .)"
  "$CCP" trim >"$WORK/real.out" 2>&1; n1="$(find "$I" -type d -name 's-*' | grep -c .)"
  check "cargo: the sessions go from $n0 to 1" [ "$n1" = 1 ]
  check "cargo: still up to date after a trim" bash -c "! printf '%s' \"\$1\" | grep -q Compiling" _ "$(bld)"
  echo 'pub fn c() -> u32 { 3 }' >>"$A/src/lib.rs"
  check "cargo: the next change builds" bash -c "cd '$A' && RUSTFLAGS= cargo rustc --offline --lib -- 2>&1 | grep -q Finished"
else echo "skip the real build (no cargo or no flock)"; fi

printf 'GC_TRIM_SKIP=""\n' >>"$CFG"
if [ "$HAVE_FLOCK" = 1 ]; then "$CCP" trim >/dev/null 2>&1
  check "... unless GC_TRIM_SKIP is empty" test ! -e "$X/incremental/foo-1a2b/s-hpbq28gbl8-aaaa-hash1"; fi

echo "trim-smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
