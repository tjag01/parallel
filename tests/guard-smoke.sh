#!/usr/bin/env bash
# tests/guard-smoke.sh: a test script whose scratch directory cannot be made (a full disk) stops there. One that goes on
# runs with empty paths: `tmux kill-server` in its exit trap then stops the default tmux server, where real lanes live,
# and its files land in /. Every script in tests/ that makes a scratch directory is tried, with each of its directories
# failing in turn. The scripts see only the commands below, so one that goes on is stopped at its first step, harmlessly.
# Run from the repo root: bash tests/guard-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
DIR="${1:-$ROOT/tests}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-gd.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
trap 'rm -rf -- "${WORK:?}"' EXIT
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
mkdir "$WORK/bin" "$WORK/made"
for x in bash dirname; do ln -s "$(command -v "$x")" "$WORK/bin/$x"; done
printf '#!/bin/sh\nexit 0\n' >"$WORK/bin/claude"
cat >"$WORK/bin/mktemp" <<STUB
#!/bin/sh
read -r n <"$WORK/n"; n=\$((n + 1)); echo \$n >"$WORK/n"
[ \$n != "\$FAIL_AT" ] || { echo "mktemp: No space left on device" >&2; exit 1; }
"$(command -v mktemp)" -d "$WORK/made/XXXXXX"
STUB
# Any other command is a step past the guard: note it and stop the script before its next one.
for x in tmux mkdir git cp mv rm ln cat chmod uname seq env sed grep id date; do
  printf '#!/bin/sh\necho "%s" >>"%s"\nkill -9 $PPID\n' "$x" "$WORK/went-on" >"$WORK/bin/$x"
done
chmod +x "$WORK"/bin/{claude,mktemp,tmux,mkdir,git,cp,mv,rm,ln,cat,chmod,uname,seq,env,sed,grep,id,date}
run() { # SCRIPT N: its Nth mktemp fails (0: none does); 0 when it got past its scratch directories
  echo 0 >"$WORK/n"; : >"$WORK/went-on"
  { (cd "$WORK/made" && env -u TMUX -u KEEP FAIL_AT="$2" PATH="$WORK/bin" "$BASH" "$1") </dev/null >"$WORK/out" 2>&1; RC=$?; } 2>/dev/null
  [ -s "$WORK/went-on" ]
}
tried=0
for s in "$DIR"/*.sh; do
  b="${s##*/}"; [ "$b" != guard-smoke.sh ] && grep -q '="$(.*mktemp -d ' "$s" || continue
  run "$s" 0; read -r made <"$WORK/n"
  [ "$made" -ge 1 ] || { no "$b makes no scratch directory before its first step"; continue; }
  tried=$((tried + 1))
  for ((i = 1; i <= made; i++)); do
    if run "$s" "$i" || [ "$RC" = 0 ]; then no "$b goes on without its scratch directory $i of $made (exit $RC, next: $(tr '\n' ' ' <"$WORK/went-on"))"
    else ok "$b stops when its scratch directory $i of $made cannot be made"; fi
  done
done
if [ "$tried" -ge 28 ]; then ok "all $tried scripts were tried"; else no "only $tried scripts were tried"; fi
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
