#!/usr/bin/env bash
# tests/files-smoke.sh: Parallel never deletes or overwrites work it cannot give back. gc under a broad glob keeps a
# directory with a git repository, an env file or tracked files in it; the merge queue makes its own worktree again without
# git forgetting a lane whose directory is away; a parked worktree with an ignored file that main now has is not reused.
# Checks that begin with "normal:" hold for the versions before too. Needs git and tar; no relay is started.
# Run from the repo root: bash tests/files-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-fi.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory"; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpfi.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; } && [ -n "$TMUX_TMPDIR" ] || { echo "no directory for the test's own tmux server"; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
export GIT_ALLOW_PROTOCOL=file   # git reaches only repositories on this disk
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
RH="$WORK/rhome"
mkdir -p "$HOME/Downloads" "$WORK/bin" "$RH"
unset TMUX
cd "$WORK" || exit 1
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
finish() { tmux kill-server 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT

# Stand-ins: the other machine; a du that writes an env file into what it measures (work that appears after gc has
# decided); a find that fails when it looks for env files. The last two act only while $WORK/late or $WORK/nofind is there.
cat >"$WORK/bin/ssh" <<STUB
#!/usr/bin/env bash
while [ \$# -gt 0 ]; do case "\$1" in -o|-p|-i|-l|-F|-J) shift 2 ;; --) shift; break ;; -*) shift ;; *) break ;; esac; done
[ "\$1" = box ] || exit 255; shift
cd "$RH" && exec env -u TMUX HOME="$RH" sh -c "\$*"
STUB
cat >"$WORK/bin/du" <<STUB
#!/usr/bin/env bash
"$(command -v du)" "\$@"; rc=\$?
[ -e "$WORK/late" ] && echo KEY=1 >"\${!#}/.env"
exit \$rc
STUB
cat >"$WORK/bin/find" <<STUB
#!/usr/bin/env bash
if [ -e "$WORK/nofind" ]; then case " \$* " in *" .env "*) exit 1 ;; esac; fi
exec "$(command -v find)" "\$@"
STUB
chmod +x "$WORK/bin/ssh" "$WORK/bin/du" "$WORK/bin/find"
export PATH="$WORK/bin:$PATH"

R="$WORK/repo"; L="$R-lanes"
git init -q -b main "$R"; printf 'target/\nbuild/\ncache/\nnode_modules/\n.env\nsecret/\n*.loc\nplain\n' >"$R/.gitignore"; echo one >"$R/f"
git -C "$R" add -A; git -C "$R" commit -q -m init; git clone -q "$R" "$RH/proj"
"$CCP" init --repo "$R" --lanes 6 >/dev/null
CONF="$XDG_CONFIG_HOME/cc-parallel/config"; cp "$CONF" "$WORK/conf"
S="$XDG_STATE_HOME/cc-parallel"; ST="$S/status"; LOG="$S/relay/log/relay.log"; mkdir -p "$ST" "$S/relay/inbox"
conf() { { cat "$WORK/conf"; printf 'CLAUDE_BIN=true\nHOLD_FILE=%q\nHOLD_MIN_FREE_MB=\n' "$WORK/hold"; cat; } >"$CONF"; }; echo FREE >"$WORK/hold"

echo "--- gc"
conf <<<'GC_GLOBS="target/* build cache node_modules src/gen"
GC_MIN_AGE_MIN=0'
kept() { [ -e "$1/$2" ] && grep -qF "gc: keep $1 ($3" <<<"$out"; }   # DIR FILE-IN-IT WHY
O=build/openssl-sys-0123456789abcdef/out
mkdir -p "$L/b/target/debug/deps" "$L/b/target/debug/$O/src/.git" "$L/b/node_modules/pkg" "$L/b/cache"
echo o >"$L/b/target/debug/deps/o"; echo x >"$L/b/target/debug/$O/.env"; : >"$L/b/target/debug/$O/src/.git/HEAD"
echo x >"$L/b/node_modules/pkg/.env"; echo x >"$L/b/node_modules/pkg/.env.local"; for x in example sample template; do echo x >"$L/b/cache/.env.$x"; done
git init -q -b main "$L/b/target/spike/clone"; git -C "$L/b/target/spike/clone" commit -q --allow-empty -m unpushed
git init -q --bare "$L/b/target/bare/keep.git"; mkdir -p "$L/b/target/sub/a b"; echo "gitdir: elsewhere" >"$L/b/target/sub/a b/.git"
mkdir -p "$L/b/target/conf/deep/er" "$L/b/build/app"; echo KEY=1 >"$L/b/target/conf/deep/er/.env"; echo KEY=1 >"$L/b/build/app/.env.local"
mkdir -p "$L/c/src/gen" "$L/c/node_modules/pkg/.git"; echo x >"$L/c/src/gen/api.rs"; git -C "$L/c" add src; git -C "$L/c" commit -q -m gen
echo x >"$L/c/src/gen/more.rs"; : >"$L/c/node_modules/pkg/.git/HEAD"
mkdir -p "$L/d/build"; echo o >"$L/d/build/o"; mv "$L/d/.git" "$L/d/.git.real"; echo "gitdir: $WORK/nowhere" >"$L/d/.git"   # git cannot tell
mkdir -p "$L/e/target/.cc-parallel-gc.77.old/clone/.git" "$L/e/target/.cc-parallel-gc.78.debug/deps" "$L/e/target/x" "$L/e/target/y"   # left by an older gc
sleep 1
find "$L" -type f | sort >"$WORK/before"
out="$("$CCP" gc --dry-run)"; find "$L" -type f | sort >"$WORK/after"
check "dry run: names a repository in it" grep -qF "gc: keep $L/b/target/spike (it holds a git repository: clone/.git)" <<<"$out"
check "normal: dry run lists the real caches and removes nothing" eval 'grep -qF "would remove $L/b/target/debug" <<<"$out" && cmp -s "$WORK/before" "$WORK/after"'
out="$("$CCP" gc)"; printf '%s\n' "$out"
check "a repository with an unpushed commit is kept, and why" kept "$L/b/target/spike" clone/.git/HEAD "it holds a git repository: clone/.git)"
check "a bare repository" kept "$L/b/target/bare" keep.git/HEAD "it holds a git repository: keep.git)"
check "a .git file (submodule, worktree) too" kept "$L/b/target/sub" "a b/.git" "it holds a git repository: a b/.git)"
check "a .env deep inside" kept "$L/b/target/conf" deep/er/.env "it holds an env file: deep/er/.env)"
check "a .env.local" kept "$L/b/build" app/.env.local "it holds an env file: app/.env.local)"
check "files git tracks, with the untracked ones beside them" kept "$L/c/src/gen" more.rs "git tracks files in it: api.rs)"
check "a repository in node_modules" kept "$L/c/node_modules" pkg/.git/HEAD "it holds a git repository: pkg/.git)"
check "git cannot tell: kept" kept "$L/d/build" o "cannot tell whether git tracks files in it"
check "what an older gc renamed away is kept when it holds a repository, and said once" eval '[ -d "$L/e/target/.cc-parallel-gc.77.old/clone/.git" ] && [ "$(grep -cF "gc: keep $L/e/target/.cc-parallel-gc.77.old (left by an earlier gc; it holds a git" <<<"$out")" = 1 ]'
check "normal: ... and removed when it does not" test ! -e "$L/e/target/.cc-parallel-gc.78.debug"
check "normal: a cargo cache goes, whatever its build scripts cloned" test ! -e "$L/b/target/debug"
check "normal: node_modules goes, with the env files its packages ship" test ! -e "$L/b/node_modules"
check "normal: .env.example, .env.sample and .env.template hold nothing back" test ! -e "$L/b/cache"
rm -f "$L/d/.git"; mv "$L/d/.git.real" "$L/d/.git"

mkdir -p "$L/e/build"; echo o >"$L/e/build/o"; sleep 1; touch "$WORK/late"; out="$("$CCP" gc)"; rm -f "$WORK/late"
check "an env file written after gc decided: the directory is back in its place" eval 'kept "$L/e/build" .env "it holds an env file: .env)" && [ -f "$L/e/build/o" ] && ! ls -a "$L/e" | grep cc-parallel-gc'
rm -f "$L/e/build/.env"; sleep 1; touch "$WORK/nofind"; out="$("$CCP" gc)"; rm -f "$WORK/nofind"
check "find cannot tell: kept" kept "$L/e/build" o "cannot tell whether it holds work"
"$CCP" gc >/dev/null; check "normal: once nothing is in the way it goes" test ! -e "$L/e/build"

echo "--- the merge queue's worktree"
conf <<<'MERGE_QUEUE=on
MERGE_TEST=true'
W="$S/merge/work"
land() { # LANE CODE: the lane commits a file and the queue lands it
  local d; d="$L/$(tr '[:upper:]' '[:lower:]' <<<"$1")"
  printf '%s %s opus task -\n' "$(date +%s)" "$2" >"$ST/$1.sprint"; printf '%s.md\n' "$2" >"$ST/$1.file"; printf '# %s\n' "$2" >"$HOME/Downloads/$2.md"
  git -C "$d" reset -q --hard main; echo "$2" >"$d/$2.txt"; git -C "$d" add "$2.txt"; [ -z "${WITH_LOC:-}" ] || { echo base >"$d/m.loc"; git -C "$d" add -f m.loc; }; git -C "$d" commit -q -m "$2"
  "$CCP" merge add "$1" >/dev/null; "$CCP" merge run >/dev/null 2>&1; git -C "$R" cat-file -e "main:$2.txt" 2>/dev/null
}
git -C "$L/f" checkout -q --detach; git -C "$L/f" commit -q --allow-empty -m "only here"; F="$(git -C "$L/f" rev-parse HEAD)"
mv "$L/f" "$WORK/away"
check "normal: the first landing makes the queue's worktree" land C M1
git -C "$R" worktree list --porcelain >"$WORK/list"
check "a lane whose directory is away is not forgotten" grep -q "^worktree $L/f$" "$WORK/list"
rm -rf "${W:?}"; check "normal: its worktree deleted: the queue still lands" land C M2
mv "$WORK/away" "$L/f"
check "the lane is back, on its commit" test "$(git -C "$L/f" rev-parse HEAD 2>/dev/null)" = "$F"
check "... which git still holds" eval 'git -C "$R" worktree list --porcelain | grep -c "^HEAD $F" >/dev/null'
git -C "$R" worktree lock "$W"; rm -rf "${W:?}"; mkdir "$W"; echo junk >"$W/.git"
check "broken, and its entry locked as a killed 'worktree add' leaves it: it still lands" land C M3
printf 'MERGE_TEST=%q\n' "echo x >>'$WORK/tested'" >>"$CONF"; echo MY=key >"$R/m.loc"; git -C "$L/c" reset -q --hard main; WITH_LOC=1 land C M5
check "landed work that brings a file git ignored in your checkout: yours stays, and the log names it" eval 'grep -qx MY=key "$R/m.loc" && grep -q "MERGE .*files of yours .* in the way .*: m.loc" "$LOG"'
"$CCP" merge run >/dev/null 2>&1; "$CCP" merge run >/dev/null 2>&1
check "... the tests are not run again meanwhile, and status says what it waits for" eval '[ "$(grep -c "" "$WORK/tested")" = 1 ] && grep -q "WAITS: files of yours .*: m.loc" <<<"$("$CCP" status 2>/dev/null)"'
rm -f "$R/m.loc"; "$CCP" merge run >/dev/null 2>&1
check "... and once you moved it, the work lands" eval 'git -C "$R" cat-file -e main:M5.txt 2>/dev/null && [ -e "$R/M5.txt" ]'
git init -q -b main "$S"; echo a >"$S/mine"; git -C "$S" add mine; git -C "$S" commit -q -m mine; echo b >"$S/mine"
rm -rf "${W:?}"; mkdir "$W"
check "half made, without a .git, inside another repository: it still lands" land C M4
check "... and that repository's changes stay" grep -qx b "$S/mine"
rm -rf "${S:?}/.git"
check "one entry for the queue, one for each lane" test "$(git -C "$R" worktree list | grep -c '')" = 7

echo "--- a parked worktree"
conf <<EOC
SCALE_LANE_MB=1
SCALE_KEEP_MB=1
SCALE_MIN_DISK_GB=0
SCALE_MAX_LOAD=9999
SCALE_MAX=9
MACHINES="mac"
MACHINE_HOST_mac="box"
MACHINE_REPO_mac="$RH/proj"
MACHINE_LANE_MB_mac=1
MACHINE_KEEP_MB_mac=1
MACHINE_BATTERY_mac=on
MACHINE_MAX_mac=3
SCALE_STABLE=0
GC_GLOBS="cache"
GC_MIN_AGE_MIN=0
EOC
"$CCP" scale probe
"$CCP" scale add local >/dev/null; "$CCP" scale add mac >/dev/null
RL="$RH/proj-lanes"
check "normal: a lane here and one on the other machine" test -d "$L/x1" -a -d "$RL/mac1"
for d in "$L/x1" "$RL/mac1"; do
  echo "KEY=mine" >"$d/.env"; mkdir -p "$d/secret" "$d/target"; echo mine >"$d/secret/k"; echo mine >"$d/a b.loc"; echo mine >"$d/plain"; echo o >"$d/target/o"
done
"$CCP" scale park X1 >/dev/null; "$CCP" scale park mac1 >/dev/null
mkdir -p "$RL/mac1/cache/clone/.git"; : >"$RL/mac1/cache/clone/.git/HEAD"; sleep 1; "$CCP" scale gc >"$WORK/gc.out"
check "scale gc keeps a repository on the other machine" eval '[ -f "$RL/mac1/cache/clone/.git/HEAD" ] && grep -qF "mac: gc: keep $RL/mac1/cache (it holds a git repository" "$WORK/gc.out"'
X1="$(git -C "$L/x1" rev-parse HEAD)"
# main now tracks each: a file, a file where the lane has a directory, a name with a space, a directory where it has a file
mkdir "$R/plain"; echo base >"$R/plain/in"; echo base >"$R/.env"; echo base >"$R/secret"; echo base >"$R/a b.loc"
git -C "$R" add -f .env secret "a b.loc" plain; git -C "$R" commit -q -m "main has them"
out="$("$CCP" scale add local 2>&1)"; out="$out $("$CCP" scale add mac 2>&1)"
mine() { [ "$(cat "$1/.env" "$1/secret/k" "$1/a b.loc" "$1/plain" 2>/dev/null | tr '\n' ' ')" = "KEY=mine mine mine mine " ]; }
named() { local w x; w="$(why X1)"; for x in .env secret "a b.loc" plain; do [[ $w == *"would overwrite or remove"*"$x"* ]] || return 1; done; }
why() { grep "SCALE cannot use $1 on" "$LOG" | tail -n 1; }
check "ignored files main now has: all left as they were" mine "$L/x1"
check "... and the worktree at the commit it had" test "$(git -C "$L/x1" rev-parse HEAD)" = "$X1"
check "... the log names them" named
check "... and the lane gets the next name" grep -q "added lane X2 on local" <<<"$out"
check "the same on the other machine" eval 'mine "$RL/mac1" && [[ "$(why mac1)" == *"would overwrite or remove"*.env* ]] && grep -q "added lane mac2 on mac" <<<"$out"'
"$CCP" scale park X2 >/dev/null; mkdir -p "$L/x2/target"; echo o >"$L/x2/target/o"; git -C "$R" commit -q --allow-empty -m newer
out="$("$CCP" scale add local 2>&1)"
check "a parked worktree with nothing in the way is reused, with its build cache" eval '[ -f "$L/x2/target/o" ] && [ "$(git -C "$L/x2" rev-parse HEAD)" = "$(git -C "$R" rev-parse main)" ]'
for d in .env "a b.loc" secret plain; do rm -rf "${L:?}/x1/$d"; done
"$CCP" scale add local >/dev/null 2>&1
check "so is the first one, once its files are moved out of the way" eval 'grep -q "^X1 " "$S/scale/lanes" && [ -f "$L/x1/target/o" ] && grep -qx base "$L/x1/.env"'

echo "files-smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
