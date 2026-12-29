#!/usr/bin/env bash
# tests/claims-smoke.sh: keeping lanes off each other's files. MERGE_BUMP: two lanes' changelog entries and the version
# are settled by the merge queue as each lands, with no conflict. CONFLICT_ACT: a new overlap sends the later lane a
# note (tell, pause), and a rebase note when the other lane's work lands, the pair clears or the other runs done.
# CLAIMS: a task's **Files:** line is claimed when the relay launches it; another lane's launch that meets it, or meets
# a change not on main yet, waits; CLAIMS_UNDECLARED=reject refuses a task with no Files line; claims let.
# Needs tmux and git. Run from the repo root: bash tests/claims-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-cl.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpcl.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$WORK/bin" "$WORK/stub"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-80}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
finish() { tmux kill-server 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT
G() { git -c user.email=t@example.com -c user.name=t "$@"; }

# A stub claude: records its arguments, echoes the lines it is sent; /exit ends it.
cp "$(command -v bash)" "$WORK/stub/claude"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$WORK/stub/claude" "$WORK/stub/claude.sh" >"$WORK/bin/claude"; chmod +x "$WORK/bin/claude"
cat >"$WORK/stub/claude.sh" <<'EOF'
printf '%s\n' "$@" >"$HOME/claude-args-$CC_PARALLEL_LANE"
while IFS= read -r line; do printf '%s\n' "$line" >>"$HOME/claude-input-$CC_PARALLEL_LANE"; [ "$line" = /exit ] && exit 0; done
EOF
export PATH="$WORK/bin:$PATH"

R="$WORK/repo"; git init -q -b main "$R"
printf '1.4.9\n' >"$R/VERSION"; printf '# Changelog\n\n## 1.4.9 (1 Dec 2026)\n\n- The start.\n' >"$R/CHANGELOG.md"
mkdir -p "$R/src" "$R/docs"; printf 'one\n' >"$R/src/api.txt"; printf 'two\n' >"$R/docs/guide.md"
G -C "$R" add -A && G -C "$R" commit -q -m init
"$CCP" init --repo "$R" --lanes 3 >/dev/null
C="$XDG_CONFIG_HOME/cc-parallel/config"
printf 'POLL=1\nCLAUDE_BIN=%q\nMODEL_FLOOR=opus\nMERGE_QUEUE=on\nMERGE_BUMP=on\nMERGE_VERSION_FILE=VERSION\nCONFLICT_ACT=tell\n' "$WORK/bin/claude" >>"$C"
S="$XDG_STATE_HOME/cc-parallel"; ST="$S/status"; LOG="$S/relay/log/relay.log"; P="$HOME/Downloads"; mkdir -p "$ST"
B="$R-lanes/b"; CL="$R-lanes/c"
task() { printf '%s %s opus task -\n' "$(date +%s)" "$2" >"$ST/$1.sprint"; printf '%s.md\n' "$2" >"$ST/$1.file"; printf '# %s · a task\n' "$2" >"$P/$2.md"; }   # LANE CODE: as launch records it
commit() { mkdir -p "$(dirname "$1/$2")"; printf '%s\n' "$3" >"$1/$2" && G -C "$1" add -A && G -C "$1" commit -q -m "$2: $3"; }   # DIR FILE TEXT
done_() { sleep 1; "$CCP" "done" "$2" --lane "$1" >/dev/null; }   # a second apart: done times are whole seconds
scan() { touch "$ST/B" "$ST/C"; sleep 1; "$CCP" conflict-scan; }   # as after the lanes' hooks ran
on_main() { G -C "$R" show "main:$1" 2>/dev/null; }
inbox() { cat "$S"/relay/inbox/"$1"-*-relay.txt 2>/dev/null; }

# 1. MERGE_BUMP and CONFLICT_ACT=tell. Lane B starts first; lane C, later, also creates b.txt: C is told about it.
"$CCP" land-tick   # the queue starts counting dones from now
task B T1; sleep 1; task C T2
commit "$B" b.txt "from b"; commit "$B" changes/T1.md "- **B's feature.** It does b."
printf 'c draft\n' >"$CL/b.txt"
scan
check "the radar sees B and C both change b.txt" grep -q '^B C b.txt$' "$ST/conflicts"
check "the later lane (C) is sent a tell note" bash -c "grep -q '^T2_OVERLAP_[0-9]*.md ' <<<\"\$(cat '$S'/relay/inbox/C-*-relay.txt)\""
note="$(ls "$P"/T2_OVERLAP_*.md 2>/dev/null | head -n 1)"
check "the note names the other lane, the file, and says to keep it small" bash -c "grep -q 'lane B (task T1)' '$note' && grep -qx -- '- b.txt' '$note' && grep -q 'keep your changes to them small' '$note'"
check "B, which started first, is not told" bash -c "! ls '$S'/relay/inbox/B-*-relay.txt >/dev/null 2>&1"
check "the note is logged" grep -q "OVERLAP C: tell note sent (T2_OVERLAP_" "$LOG"
check "the note is kept as the pair's act" grep -q '^C T2 tell B ' "$ST/conflicts.d/B-C.act"
rm -f "$S"/relay/inbox/C-*-relay.txt
done_ B T1; "$CCP" land-tick
check "B lands" wait_for 'on_main b.txt | grep -qx "from b"'
check "... as the next version, in one commit of the queue's" wait_for 'on_main VERSION | grep -qx 1.4.10'
check "the changelog has B's entry under 1.4.10, above 1.4.9" bash -c "on() { git -C '$R' show main:CHANGELOG.md; }; on | grep -q '^## 1.4.10 (' && on | grep -q \"^- \*\*B's feature\" && [ \"\$(on | grep -n '^## ' | head -n 1 | cut -d: -f2-)\" != '## 1.4.9 (1 Dec 2026)' ]"
check "the entry file is gone from main" bash -c "! git -C '$R' cat-file -e main:changes/T1.md 2>/dev/null"
check "the landing says its version" wait_for 'grep -q "MERGE B: T1 .* landed: on main, as v1.4.10, untested" "$LOG"'   # main moves just before the log line
check "C, told about b.txt, gets a rebase note when B lands" wait_for 'inbox C | grep -q "^T2_REBASE_"'
check "... saying B's work landed" bash -c "grep -q \"Lane B's work just landed\" \"\$(ls '$P'/T2_REBASE_*.md | head -n 1)\" && grep -q 'git rebase main' \"\$(ls '$P'/T2_REBASE_*.md | head -n 1)\""
check "the act is cleared" test ! -f "$ST/conflicts.d/B-C.act"
rm -f "$S"/relay/inbox/C-*-relay.txt "$CL/b.txt"

# 2. C lands next, with its own entry file: no conflict on VERSION or CHANGELOG though both lanes "added" an entry.
commit "$CL" c.txt "from c"; commit "$CL" changes/T2.md "- **C's fix.** It fixes c."
done_ C T2; "$CCP" land-tick
check "C lands, rebased, with no conflict" wait_for 'on_main c.txt | grep -qx "from c"'
check "the version is raised again" bash -c "git -C '$R' show main:VERSION | grep -qx 1.4.11"
check "both entries are in the changelog, newest first" bash -c "git -C '$R' show main:CHANGELOG.md | grep '^## ' | head -n 3 | tr '\n' '|' | grep -q '^## 1.4.11 (.*|## 1.4.10 (.*|## 1.4.9 (1 Dec 2026)|$'"
check "doctor checks MERGE_BUMP" bash -c "'$CCP' doctor | grep -q 'MERGE_BUMP: VERSION is at 1.4.11 on main'"

# 3. CONFLICT_ACT=pause with no merge queue: C is paused, and told to carry on once B runs done.
printf 'MERGE_QUEUE=off\nCONFLICT_ACT=pause\n' >>"$C"
G -C "$B" reset -q --hard main; G -C "$CL" reset -q --hard main
task B T3; sleep 1; task C T4
printf 'b edit\n' >>"$B/src/api.txt"; printf 'c edit\n' >>"$CL/src/api.txt"
scan
check "C is sent a pause note" bash -c "grep -q 'stop editing now' \"\$(ls '$P'/T4_OVERLAP_*.md | head -n 1)\" && grep -q '^C T4 pause B ' '$ST/conflicts.d/B-C.act'"
rm -f "$S"/relay/inbox/C-*-relay.txt
done_ B T3; scan
check "once B runs done, C is told its pause is over" bash -c "f=\$(ls '$P'/T4_REBASE_*.md | head -n 1); grep -q 'has finished its task' \"\$f\" && grep -q 'your pause is over' \"\$f\""
check "status shows no act left" test ! -f "$ST/conflicts.d/B-C.act"
rm -f "$S"/relay/inbox/*-relay.txt; G -C "$B" checkout -q -- .; G -C "$CL" checkout -q -- .; scan

# 3b. Notes written in the same second: C overlaps A and B, both run done, and one look tells C twice. The clock's
# HHMMSS stands still here, so the two notes want the same name; each must keep its own text and its queued sha.
A="$R"; mkdir -p "$WORK/clock"; rd="$(command -v date)"
printf '#!/bin/sh\ncase "$*" in *+%%H%%M%%S*) echo 120000 ;; *) exec "%s" "$@" ;; esac\n' "$rd" >"$WORK/clock/date"; chmod +x "$WORK/clock/date"
task A T10; task B T11; sleep 1; task C T12
printf 'a edit\n' >>"$A/src/api.txt"; printf 'b edit\n' >>"$B/docs/guide.md"
printf 'c edit\n' >>"$CL/src/api.txt"; printf 'c edit\n' >>"$CL/docs/guide.md"
fresh() { local f s n=0; while read -r f s; do n=$((n + 1)); [ "$({ sha256sum "$P/$f" 2>/dev/null || shasum -a 256 "$P/$f"; } | cut -c1-8)" = "$s" ] || return 1; done < <(inbox C); [ "$n" = 2 ]; }
( PATH="$WORK/clock:$PATH"; touch "$ST/A"; scan )
check "C is told about A and about B in one second, in two files as queued" fresh
rm -f "${S:?}"/relay/inbox/C-*-relay.txt
( PATH="$WORK/clock:$PATH"; done_ A T10; done_ B T11; touch "$ST/A"; scan )
check "so are its two rebase notes" fresh
check "... one about each lane" bash -c "cat '$P'/T12_REBASE_120000-C*.md | grep -q 'Lane A has finished' && cat '$P'/T12_REBASE_120000-C*.md | grep -q 'Lane B has finished'"
rm -f "${S:?}"/relay/inbox/*-relay.txt "${ST:?}"/A.sprint "${ST:?}"/A.done
for d in "$A" "$B" "$CL"; do G -C "$d" checkout -q -- .; done; touch "$ST/A"; scan

# 4. CLAIMS through the relay. B's task claims src/*; C's claims src/api.txt and waits until B runs done.
printf 'CLAIMS=on\nCONFLICT_ACT=off\nCLAIMS_UNDECLARED=reject\n' >>"$C"   # the relay reads its config as it starts
for l in B C; do rm -f "$ST/$l.sprint" "$ST/$l.done"; done
printf '# T5 · api work\n**Files:** `src/*`, docs/API.md\n' >"$P/T5.md"
printf '# T6 · api fix\n**Files:** src/api.txt\n' >"$P/T6.md"
check "claims check reads the Files line" bash -c "'$CCP' claims check C T6.md | grep -q '^T6.md claims: src/api.txt'"
"$CCP" up >/dev/null; wait_for "[ -f '$S/relay/log/heartbeat' ]"
"$CCP" queue B T5.md opus task >/dev/null
check "B launches and its claim is kept" wait_for "grep -q '^T5 ' '$ST/B.claims' 2>/dev/null"
check "the claim lists the globs" bash -c "sed -n 2p '$ST/B.claims' | grep -qx 'src/\*,docs/API.md'"
check "B's kickoff names its claims" wait_for "grep -qs 'This task claims src/\*,docs/API.md' '$HOME/claude-args-B'"
check "B's kickoff says to leave VERSION and the changelog alone" grep -qs 'Do not change the version in VERSION and CHANGELOG.md' "$HOME/claude-args-B"
"$CCP" queue C T6.md opus task >/dev/null
check "C's launch is held: its Files meet B's open claim" wait_for 'grep -q "HOLD C-.*overlap lane B.s open task T5" "$LOG"'
check "claims lists B's" bash -c "'$CCP' claims | grep -q 'lane B · T5 · src/\*,docs/API.md'"
check "status shows the standing claim" bash -c "'$CCP' status | grep -q '^claims: on, standing: lane B T5'"
done_ B T5
check "once B runs done, C launches" wait_for "[ -f '$HOME/claude-args-C' ]"

# 5. Unlanded changes count too: B (done) left docs/guide.md changed; a task claiming docs/* waits for it.
printf 'b docs\n' >>"$B/docs/guide.md"; scan
printf '# T7 · docs\n**Files:** docs/\n' >"$P/T7.md"
check "claims check sees B's unlanded change" bash -c "'$CCP' claims check A T7.md | grep -q 'held: lane B has changed docs/guide.md'"
check "a change put back (the same as main) no longer counts" bash -c "git -C '$B' checkout -q -- docs/guide.md && '$CCP' claims check A T7.md | grep -q '^free'"
printf 'b docs\n' >>"$B/docs/guide.md"
check "claims let lets the next launch through" bash -c "'$CCP' claims let A >/dev/null && '$CCP' claims check A T7.md | grep -q '^free'"
check "a ground launch is never held" bash -c "rm -f '$ST/A.claims-let'; '$CCP' claims check A T7.md ground | grep -q '^free'"

# 6. CLAIMS_UNDECLARED=reject refuses a task with no Files line.
printf '# T8 · anything\n' >"$P/T8.md"; "$CCP" queue A T8.md opus task >/dev/null
check "a task with no Files line is refused, with how to fix it" wait_for 'grep -q "REJECT A-.*T8.md has no \*\*Files:\*\* line" "$LOG"'
check "doctor checks the claims settings" bash -c "'$CCP' doctor | grep -q 'ok    claims: on; a task with no \*\*Files:\*\* line is reject'"

echo; echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
