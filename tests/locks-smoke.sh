#!/usr/bin/env bash
# tests/locks-smoke.sh: a directory lock has one holder, also where mkdir exits 0 for a directory that another process
# made a moment earlier (Rust's coreutils to 0.10, on Ubuntu 25.10 and 26.04). A stand-in mkdir does that every time, so
# a lock that goes by the exit status fails here on any system. Run from the repo root: bash tests/locks-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-locks.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
not() { ! "$@"; }

# The functions as they are in cc-parallel, each on its own.
fn() { awk -v f="$1() {" 'index($0, f) == 1 { on = 1 } on { print } on && (/^}/ || (index($0, f) == 1 && /}( *#.*)?$/) || /; }$/) { exit }' "$CCP"; }
for f in make_dir slot_lock wake_lock mk_lock lock_held proc_is pid_alive slot_born lessons_lock; do
  fn "$f" >"$WORK/fn"; [ -s "$WORK/fn" ] && . "$WORK/fn" && declare -F "$f" >/dev/null || { echo "cannot read $f from cc-parallel" >&2; exit 1; }
done
lessons_dir() { echo "$WORK/lessons"; }
mtime() { stat -c %Y -- "$1" 2>/dev/null || stat -f %m -- "$1" 2>/dev/null; }

# race N: twelve processes make one directory at the same moment, N times; prints how many rounds had not one winner
race() {
  local i k bad=0
  for ((i = 0; i < $1; i++)); do
    for ((k = 0; k < 12; k++)); do ( while [ ! -e "$WORK/go$i" ]; do :; done; make_dir "$WORK/r$i" && echo "$k" >>"$WORK/won$i" ) & done
    sleep 0.05; : >"$WORK/go$i"; wait
    [ "$(cat "$WORK/won$i" 2>/dev/null | wc -l | tr -d ' ')" = 1 ] || bad=$((bad + 1))
  done
  echo "$bad"
}
check "this system's mkdir: one winner in each of 40 rounds" test "$(race 40)" = 0
rm -rf -- "${WORK:?}"/go* "${WORK:?}"/r[0-9]* "${WORK:?}"/won*

mkdir -p "$WORK/bin"; REAL="$(command -v mkdir)"
printf '#!/bin/sh\n"%s" "$@" 2>/dev/null && exit 0\nfor d in "$@"; do :; done\n[ -d "$d" ]\n' "$REAL" >"$WORK/bin/mkdir"
chmod +x "$WORK/bin/mkdir"; export PATH="$WORK/bin:$PATH"; hash -r
"$REAL" "$WORK/there"
check "the stand-in exits 0 for a directory that is there" mkdir "$WORK/there"
check "make_dir does not take that for its own" not make_dir "$WORK/there"
check "make_dir takes a new one, with a space in its name" make_dir "$WORK/a new one"
check "and not where it cannot be made" not make_dir "$WORK/no/such/parent"
check "one winner in each of 10 rounds" test "$(race 10)" = 0

SLOTS="$WORK/slots"; WAKE="$WORK/wake"; "$REAL" "$SLOTS" "$WAKE" "$WORK/lessons"
check "build slots: the lock is taken" slot_lock
check "build slots: not twice" not slot_lock
check "wake: the lock is taken" wake_lock
check "wake: not twice" not wake_lock
check "lessons: the lock is taken" lessons_lock
check "lessons: not twice" not lessons_lock
check "review, merge queue, inbox, scaling: the lock is taken" mk_lock "$WORK/mk"
echo "$PPID" >"$WORK/mk/pid"
check "review, merge queue, inbox, scaling: not from a live holder" not mk_lock "$WORK/mk"
check "its holder's pid stays" test "$(cat "$WORK/mk/pid")" = "$PPID"

# No other place may take a directory by mkdir's exit status.
grep -nE '(^|[^_[:alnum:]])mkdir ' "$CCP" | grep -vE '^[0-9]+: *#|mkdir -p|^[0-9]+:make_dir\(\)' |
  grep -E '(if|until|while|!|&&|\|\|) *mkdir |mkdir [^;]*(&&|\|\|)|do mkdir ' >"$WORK/bare"
check "every lock in cc-parallel goes through make_dir" test ! -s "$WORK/bare"; cat "$WORK/bare"

echo "locks-smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
