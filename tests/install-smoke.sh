#!/usr/bin/env bash
# tests/install-smoke.sh: the one-line installer (install.sh) and the setup wizard (cc-parallel init), in a throwaway
# HOME and tmux server. Needs git and tmux. Run from the repo root: bash tests/install-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-install.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpi.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$WORK/bin"
unset TMUX CC_PARALLEL_CONF PARALLEL_VERSION PARALLEL_SHA256 PARALLEL_PREFIX PARALLEL_NO_INIT PARALLEL_BASE_URL
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-40}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
sum() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
finish() { tmux kill-server 2>/dev/null; for s in "$TMUX_TMPDIR"/tmux-*/*; do tmux -S "$s" kill-server 2>/dev/null; done; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT

own="$(sed -n 's/^VERSION="\([^"]*\)".*/\1/p' "$CCP" | head -n 1)"
pin="$(sed -n 's/^PIN_VERSION="\([^"]*\)".*/\1/p' "$ROOT/install.sh")"
pinsum="$(sed -n 's/^PIN_SHA256="\([^"]*\)".*/\1/p' "$ROOT/install.sh")"
mysum="$(sum "$CCP")"

# --- The pin: the release install.sh names, and the checksum it expects of that release's bin/cc-parallel.
if [ "$pin" = "$own" ]; then
  check "install.sh's pinned checksum is bin/cc-parallel's (else run tests/pin-installer.sh)" test "$pinsum" = "$mysum"
elif git -C "$ROOT" rev-parse -q --verify "refs/tags/v$pin" >/dev/null 2>&1; then
  check "install.sh's pinned checksum is tag v$pin's bin/cc-parallel" test "$pinsum" = "$(git -C "$ROOT" show "v$pin:bin/cc-parallel" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1)"
else
  echo "note: install.sh pins v$pin, bin/cc-parallel is $own and no tag v$pin is here: pin not checked"
fi

# --- The installer, run as curl | sh runs it: from stdin, by the system's sh, with a file:// stand-in for GitHub.
BASE="$WORK/base"
mkdir -p "$BASE/v$pin/bin" "$BASE/v9.9.9/bin" "$BASE/v9.9.8/bin"
cp "$CCP" "$BASE/v$pin/bin/cc-parallel"; cp "$CCP" "$BASE/v9.9.9/bin/cc-parallel"
sed 's/^VERSION="[^"]*"/VERSION="9.9.8"/' "$CCP" >"$BASE/v9.9.8/bin/cc-parallel"
inst() { PARALLEL_BASE_URL="file://$BASE" sh -s -- "$@" <"$ROOT/install.sh"; }
P="$WORK/prefix"

if [ "$pin" = "$own" ]; then
  out="$(inst --prefix "$P" --no-init 2>&1)"; rc=$?
  check "installs the pinned release" test "$rc" = 0
  check "it lands in PREFIX/bin as a link to PREFIX/share/cc-parallel/VERSION" test "$(readlink "$P/bin/cc-parallel")" = "$P/share/cc-parallel/$pin/cc-parallel"
  check "the installed cc-parallel runs" bash -c "'$P/bin/cc-parallel' --version 2>&1 | grep -q '$pin' || '$P/bin/cc-parallel' help | grep -q 'cc-parallel $pin'"
  check "it says the checksum matched" grep -q "checksum ok" <<<"$out"
  check "it says PREFIX/bin is not on PATH, with the line to add" grep -q "export PATH=\"$P/bin:" <<<"$out"
  check "with --no-init it names the next step" grep -q "next: cc-parallel init" <<<"$out"
fi

out="$(inst --prefix "$P" --no-init --version 9.9.9 --sha256 "$mysum" 2>&1)"; rc=$?
check "installs another release given its checksum" test "$rc" = 0
check "the other release replaces the link" test "$(readlink "$P/bin/cc-parallel")" = "$P/share/cc-parallel/9.9.9/cc-parallel"
check "older versions it installed are removed" test "$(ls "$P/share/cc-parallel")" = 9.9.9

P2="$WORK/prefix2"
out="$(inst --prefix "$P2" --no-init --version 9.9.8 --sha256 "$mysum" 2>&1)"; rc=$?
check "a download whose checksum differs is refused" test "$rc" != 0
check "it says checksum mismatch" grep -q "checksum mismatch" <<<"$out"
check "and installs nothing" test ! -e "$P2/bin/cc-parallel" -a ! -e "$P2/share/cc-parallel/9.9.8/cc-parallel"
out="$(inst --prefix "$P2" --no-init --version 9.9.9 2>&1)"; rc=$?
check "a release other than the pinned one needs --sha256" test "$rc" != 0
check "and says so" grep -q 'give its SHA-256' <<<"$out"
out="$(inst --prefix "$P2" --no-init --version 9.9.9 --sha256 nothex 2>&1)"; rc=$?
check "a malformed --sha256 is refused" test "$rc" != 0
out="$(inst --prefix "$P2" --no-init --version 1.2.3 --sha256 "$mysum" 2>&1)"; rc=$?
check "a release that is not there fails cleanly" bash -c "[ $rc != 0 ] && [ ! -e '$P2/bin/cc-parallel' ]"

P3="$WORK/prefix3"; mkdir -p "$P3/bin"; ln -s "$CCP" "$P3/bin/cc-parallel"   # a git checkout's link, as on a dev machine
out="$(inst --prefix "$P3" --no-init --version 9.9.9 --sha256 "$mysum" 2>&1)"; rc=$?
check "a cc-parallel it did not install is left alone" bash -c "[ $rc != 0 ] && [ \"\$(readlink '$P3/bin/cc-parallel')\" = '$CCP' ]"
out="$(inst --prefix "$P3" --no-init --version 9.9.9 --sha256 "$mysum" --force 2>&1)"; rc=$?
check "--force replaces it" bash -c "[ $rc = 0 ] && [ \"\$(readlink '$P3/bin/cc-parallel')\" = '$P3/share/cc-parallel/9.9.9/cc-parallel' ]"
out="$(inst --prefix "$P3" --uninstall 2>&1)"; rc=$?
check "--uninstall removes what it installed" bash -c "[ $rc = 0 ] && [ ! -e '$P3/bin/cc-parallel' ] && [ ! -e '$P3/share/cc-parallel' ]"
ln -s "$CCP" "$P3/bin/cc-parallel"
out="$(inst --prefix "$P3" --uninstall 2>&1)"; rc=$?
check "--uninstall leaves a cc-parallel it did not install" bash -c "[ $rc != 0 ] && [ -L '$P3/bin/cc-parallel' ]"
out="$(PATH="$P/bin:$PATH" inst --prefix "$P" --no-init --version 9.9.9 --sha256 "$mysum" 2>&1)"; rc=$?
check "on PATH already: no PATH line" bash -c "[ $rc = 0 ] && ! grep -q 'not on your PATH' \"\$1\"" _ <(printf '%s' "$out")

out="$(inst --prefix "$WORK/prefix4" --version 9.9.9 --sha256 "$mysum" 2>&1)"; rc=$?   # output captured: no one to ask
check "without a terminal it does not start the wizard, and names the next step" bash -c "[ $rc = 0 ] && grep -q 'next: cc-parallel init' \"\$1\"" _ <(printf '%s' "$out")

# --- The wizard. A stub claude records its arguments and stays up; tmux runs for real.
cat >"$WORK/bin/claude" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >"$HOME/claude-args-$CC_PARALLEL_LANE"
exec cat
EOF
chmod +x "$WORK/bin/claude"
export PATH="$WORK/bin:$PATH"
mkrepo() { git init -q "$1" && git -C "$1" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init; }

C1="$WORK/c1/config"; R1="$WORK/r1"; mkrepo "$R1"
out="$(CC_PARALLEL_CONF="$C1" "$CCP" init --yes --repo "$R1" --lanes 3 --model-floor opus </dev/null 2>&1)"; rc=$?
check "init --yes sets up without asking" test "$rc" = 0
check "it checks the tools first" grep -q "tmux .*ok" <<<"$out"
check "it makes the lanes asked for" test "$(git -C "$R1" worktree list | wc -l)" -eq 3
check "it writes the model floor into the config" grep -qx 'MODEL_FLOOR="opus" .*' "$C1"
check "with few lanes the memory guard stays a comment" grep -q '^# HOLD_MIN_FREE_MB=[0-9]' "$C1"
R6="$WORK/r6"; mkrepo "$R6"; CC_PARALLEL_CONF="$WORK/c6/config" "$CCP" init --yes --repo "$R6" --lanes 5 </dev/null >/dev/null 2>&1
check "with five it is set, from this machine's RAM" grep -Eq '^HOLD_MIN_FREE_MB=[1-9][0-9]+ ' "$WORK/c6/config"
check "with --yes it starts no demo" test ! -e "$HOME/Downloads/parallel-demo.md"
check "doctor reads the config it wrote" bash -c "CC_PARALLEL_CONF='$C1' '$CCP' doctor 2>&1 | grep -q 'MODEL_FLOOR\|lane A\|ok'"

C2="$WORK/c2/config"; R2="$WORK/r2"; git init -q "$R2"   # a repo with no commits yet
out="$(printf '%s\n' "$R2" y 0 2 sonnet n | CC_PARALLEL_CONF="$C2" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com "$CCP" init --wizard 2>&1)"; rc=$?
check "the wizard takes typed answers" test "$rc" = 0
check "it offers a first commit to a repo with none, so worktrees can start" bash -c "git -C '$R2' rev-parse -q --verify HEAD >/dev/null"
check "it asks again after a lane count out of range" grep -q "a number from 1 to 26" <<<"$out"
check "it makes the lanes it was told" test "$(git -C "$R2" worktree list | wc -l)" -eq 2
check "it writes the floor it was told" grep -q '^MODEL_FLOOR="sonnet"' "$C2"

C3="$WORK/c3/config"; D3="$WORK/plain dir"; mkdir -p "$D3"   # not a git repo, and a space in its path
out="$(printf '%s\n' "$D3" y y 1 none n | CC_PARALLEL_CONF="$C3" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com "$CCP" init --wizard 2>&1)"; rc=$?
check "it offers git init in a plain directory" bash -c "[ $rc = 0 ] && git -C '$D3' rev-parse -q --verify HEAD >/dev/null"
check "floor none leaves MODEL_FLOOR commented out" bash -c "! grep -q '^MODEL_FLOOR=' '$C3' && grep -q '^REPO=\"$D3\"' '$C3'"

out="$(printf '%s\n' "$R2" 2 opus y n | CC_PARALLEL_CONF="$C2" "$CCP" init --wizard 2>&1)"; rc=$?
check "over an existing config it asks, and keeps the old one as a .bak copy" bash -c "[ $rc = 0 ] && ls '$WORK/c2/' | grep -q '^config.bak-' && grep -q '^MODEL_FLOOR=\"opus\"' '$C2'"
out="$(printf '%s\n' "$R2" 2 haiku n n | CC_PARALLEL_CONF="$C2" "$CCP" init --wizard 2>&1)"; rc=$?
check "answering no leaves the existing config as it was" bash -c "[ $rc = 0 ] && grep -q '^MODEL_FLOOR=\"opus\"' '$C2'"
out="$(CC_PARALLEL_CONF="$WORK/c4/config" "$CCP" init --yes --repo "$WORK/nowhere" 2>&1)"; rc=$?
check "init --yes with no repo there fails" test "$rc" != 0
out="$(CC_PARALLEL_CONF="$WORK/c4/config" "$CCP" init --model-floor tiny --repo "$R1" 2>&1)"; rc=$?
check "an unknown model floor is refused" test "$rc" != 0
out="$(CC_PARALLEL_CONF="$WORK/c4/config" "$CCP" init --lanes 2>&1)"; rc=$?
check "an option missing its value is refused, not looped on" test "$rc" != 0

# The demo: up, then a read-only demo task queued to the first lane, which the relay launches.
C5="$WORK/c5/config"; R5="$WORK/r5"; mkrepo "$R5"
out="$(CC_PARALLEL_CONF="$C5" "$CCP" init --yes --repo "$R5" --lanes 2 --session demo --claude-bin "$WORK/bin/claude" --demo </dev/null 2>&1)"; rc=$?
check "init --demo starts Parallel" bash -c "[ $rc = 0 ] && tmux has-session -t =demo"
check "it writes the demo task into PROMPT_DIR" grep -q '^# DEMO' "$HOME/Downloads/parallel-demo.md"
check "it queues the demo to the first lane, read-only" grep -q "queued launch for lane A: parallel-demo.md (.*ground" <<<"$out"
check "it says how to watch it" grep -q "cc-parallel wall" <<<"$out"
check "the relay launches the demo in lane A" wait_for "[ -f '$HOME/claude-args-A' ]" 160
check "init --claude-bin names Claude Code in the config" grep -q "^CLAUDE_BIN=.*/bin/claude" "$C5"
check "with the read-only kickoff naming the demo file" grep -q "read-only.*parallel-demo.md" "$HOME/claude-args-A"

echo
echo "install-smoke: $pass passed, $fail failed"
[ "$fail" = 0 ]
