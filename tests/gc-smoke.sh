#!/usr/bin/env bash
# tests/gc-smoke.sh: gc never removes a build cache that is in use. On 21 Dec 2026 the relay's gc removed lane J's
# 111 GB target/debug while J's tests ran from it: the old check read mtimes two levels deep only, and a test run reads
# its binaries without changing a file. Each lane below has a target/debug whose every file and directory is three
# hours old, so only the new checks (a fresh file deep inside, the lane working, a process holding it) can keep it.
# No tmux or relay needed. Run from the repo root: bash tests/gc-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-gc.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$XDG_CONFIG_HOME/cc-parallel"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
ago() { local e=$(( $(date +%s) - $1 )); date -d "@$e" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$e" +%Y%m%d%H%M.%S; }  # touch -t, N s ago
PIDS=""
finish() { for p in $PIDS; do kill "$p" 2>/dev/null; done; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT

R="$WORK/repo"; L="$R-lanes"; ST="$XDG_STATE_HOME/cc-parallel/status"
printf 'REPO=%q\nLANES="A B C D E F G"\nSESSION=no-such-session\nHOLD_FILE=\nWAKE_CMD=\nGC_GLOBS="target/debug"\nGC_MIN_AGE_MIN=45\n' \
  "$R" >"$XDG_CONFIG_HOME/cc-parallel/config"
mkdir -p "$R" "$ST"
cache() { # LANE: a cargo-like target/debug, deep paths included, all of it three hours old
  local d; d="$L/$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')/target/debug"
  mkdir -p "$d/deps" "$d/build/foo-1a2b/out" "$d/incremental/crate-3c4d/s-5e6f"
  : >"$d/deps/libfoo.rlib"; : >"$d/build/foo-1a2b/out/gen.rs"; : >"$d/incremental/crate-3c4d/s-5e6f/dep-graph.bin"
  cp "$(command -v bash)" "$d/deps/tests_bin"   # bash, not sleep: a multicall coreutils (Ubuntu 26.04) runs by its name
  find "$d/.." -exec touch -t "$(ago 10800)" {} +
}
for l in B C D E F G; do cache "$l"; printf 'waiting %s hook\n' "$(date +%s)" >"$ST/$l"; done

# B: an old cache, its lane waiting, nothing using it. The control: gc must still remove this one.
# C: a build is writing four levels down (incremental/<crate>/<session>/), nothing at the top two levels changed.
touch "$L/c/target/debug/incremental/crate-3c4d/s-5e6f/dep-graph.bin"
# D: its lane is working.
printf 'working %s hook\n' "$(date +%s)" >"$ST/D"
# E: a process runs in it (a shell whose working directory is inside, as a build's is).
(cd "$L/e/target/debug/build/foo-1a2b/out" && exec sleep 300) >/dev/null 2>&1 & PIDS="$PIDS $!"
# F: a test binary built there is running, from elsewhere (J's case: make test-ignored runs target/debug/deps/<bin>).
# A loop of short sleeps, so killing the program leaves no long sleep behind holding the test's output open.
(cd "$WORK" && exec "$L/f/target/debug/deps/tests_bin" -c 'for _ in $(seq 300); do sleep 1; done') >/dev/null 2>&1 & PIDS="$PIDS $!"
# G: a process holds a file open inside it.
(cd "$WORK" && exec 3<"$L/g/target/debug/deps/libfoo.rlib" && exec sleep 300) >/dev/null 2>&1 & PIDS="$PIDS $!"
sleep 1

"$CCP" gc --dry-run >"$WORK/gc-dry.out" 2>&1
check "dry run: would remove the idle lane's unused old cache (B)" grep -q "would remove $L/b/target/debug" "$WORK/gc-dry.out"
check "dry run: removes nothing" test -d "$L/b/target/debug"
"$CCP" gc >"$WORK/gc.out" 2>&1
cat "$WORK/gc.out"
check "gc removes an old cache nobody uses (B)" test ! -e "$L/b/target/debug"
check "gc keeps a cache with a fresh file deep inside, past the top two levels (C)" test -f "$L/c/target/debug/deps/libfoo.rlib"
check "gc keeps a cache while its lane is working (D)" test -f "$L/d/target/debug/deps/libfoo.rlib"
check "... and says why" grep -q "keep $L/d/target/debug (lane D is working)" "$WORK/gc.out"
check "gc keeps a cache a process has its working directory in (E)" test -f "$L/e/target/debug/deps/libfoo.rlib"
check "gc keeps a cache whose built program is running (F, lane J on 21 Dec)" test -f "$L/f/target/debug/deps/tests_bin"
check "gc keeps a cache a process holds a file open in (G)" test -f "$L/g/target/debug/deps/libfoo.rlib"
check "... and says which process" grep -q "keep $L/g/target/debug (in use: pid [0-9]* " "$WORK/gc.out"
check "gc leaves no renamed-away leftovers" bash -c "! ls -a '$L'/*/target | grep -q cc-parallel-gc"

# Once the processes end and the lane stops working, the same caches go.
finish; PIDS=""; wait 2>/dev/null
printf 'waiting %s hook\n' "$(date +%s)" >"$ST/D"
"$CCP" gc >"$WORK/gc2.out" 2>&1
check "after the processes end and lane D waits, D, E, F and G are removed" \
  bash -c "for l in d e f g; do [ ! -e '$L/'\$l/target/debug ] || exit 1; done"
check "the fresh cache (C) still stays" test -d "$L/c/target/debug"

# A cache an earlier gc renamed away but did not finish removing (the relay restarted mid-rm) goes on the next run.
mkdir -p "$L/c/target/.cc-parallel-gc.123.debug/deps"
"$CCP" gc >/dev/null 2>&1
check "gc finishes removing what an earlier gc left renamed away" test ! -e "$L/c/target/.cc-parallel-gc.123.debug"

echo "gc-smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
