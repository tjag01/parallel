#!/usr/bin/env bash
# tests/stale-smoke.sh: status, doctor, the bar and the dash say when a running lane still has an old plugin or skill, what
# changed and what to do; and say nothing when nothing is old. Files are laid out as Claude Code 2.1.358 lays them out.
# Needs tmux, git and python3. Run from the repo root: bash tests/stale-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="${CCP:-$ROOT/bin/cc-parallel}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-st.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory"; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpst.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; } && [ -n "$TMUX_TMPDIR" ] || { echo "no directory for the test's own tmux server"; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$WORK/bin" "$WORK/stub"
unset TMUX CLAUDE_CONFIG_DIR CLAUDE_CODE_PLUGIN_CACHE_DIR
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-120}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
finish() { tmux kill-server 2>/dev/null; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT
G() { git -c user.email=t@example.com -c user.name=t "$@"; }

ST="$XDG_STATE_HOME/cc-parallel/status"; P="$HOME/Downloads"; CL="$HOME/.claude"; PL="$CL/plugins"
# A stub claude: it gives its hook a session id and a transcript, as the real one does, and waits.
cp "$(command -v bash)" "$WORK/stub/claude"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$WORK/stub/claude" "$WORK/stub/claude.sh" >"$WORK/bin/claude"; chmod +x "$WORK/bin/claude"
cat >"$WORK/stub/claude.sh" <<STUB
[ "\${1:-}" = --version ] && { echo "2.1.358 (Claude Code)"; exit 0; }
t="\$HOME/t-\$CC_PARALLEL_LANE.jsonl"; echo '{"type":"user"}' >>"\$t"
printf '{"session_id":"s-%s","transcript_path":"%s"}' "\$CC_PARALLEL_LANE" "\$t" | "\$CC_PARALLEL_BIN" hook working
echo "START" >>"\$HOME/log-\$CC_PARALLEL_LANE"
while IFS= read -r line; do [ "\$line" = /exit ] && exit 0; done
STUB
export PATH="$WORK/bin:$PATH"

# What Claude Code keeps: a marketplace plugin (a copy per version), one loaded from a folder of your own, a synced skill, a user skill.
iso() { python3 -I -c 'import sys,time; print(time.strftime("%Y-%m-%dT%H:%M:%S.500Z", time.gmtime(time.time() + int(sys.argv[1]))))' "$1"; }
inst() { # NAME=VERSION...: installed_plugins.json
  local x s=""; for x in "$@"; do s+="${s:+,}\"${x%%=*}@shop\":[{\"scope\":\"user\",\"installPath\":\"$PL/cache/shop/${x%%=*}/${x#*=}\",\"version\":\"${x#*=}\",\"lastUpdated\":\"$(iso 0)\"}]"; done
  printf '{"version":2,"plugins":{%s}}' "$s" >"$PL/installed_plugins.json"; }
enable() { local x s=""; for x in "$@"; do s+="${s:+,}\"${x%%=*}\":${x#*=}"; done; printf '{"theme":"dark","enabledPlugins":{%s}}' "$s" >"$CL/settings.json"; }
skill() { mkdir -p "$1"; printf -- '---\nname: %s\ndescription: d\n---\n%s\n' "${1##*/}" "$2" >"$1/SKILL.md"; }
later() { python3 -I -c 'import os,sys,time; t = time.time() + 600; [os.utime(p, (t, t)) for p in sys.argv[1:]]' "$@"; }   # as if it landed ten minutes on
mkdir -p "$PL" "$WORK/own/.claude-plugin" "$WORK/own/plugins/mine/.claude-plugin"
printf '{"name":"own","plugins":[{"name":"mine","source":"./plugins/mine"}]}' >"$WORK/own/.claude-plugin/marketplace.json"
printf '{"name":"mine","version":"1.0.0"}' >"$WORK/own/plugins/mine/.claude-plugin/plugin.json"; skill "$WORK/own/plugins/mine/skills/s" one
printf '{"shop":{"source":{"source":"github","repo":"x/y"},"installLocation":"%s"},"own":{"source":{"source":"directory","path":"%s"},"installLocation":"%s"}}' "$PL/marketplaces/shop" "$WORK/own" "$WORK/own" >"$PL/known_marketplaces.json"
base() { inst demo=1.2 other=3.0; enable demo@shop=true other@shop=true mine@own=true; }
base; skill "$CL/skills/usr" one; skill "$CL/skills/synced/acct/notes" one; skill "$CL/skills/synced/acct/quiet" one

R="$WORK/repo"; git init -q -b main "$R"; echo a >"$R/f"; skill "$R/.claude/skills/deploy" one; G -C "$R" add -A; G -C "$R" commit -qm i
"$CCP" init --repo "$R" --lanes 4 >/dev/null 2>&1
C="$XDG_CONFIG_HOME/cc-parallel/config"
# shellcheck disable=SC2016  # for the config
printf 'POLL=1\nHOLD_MIN_FREE_MB=\nCLAUDE_BIN=%q\nAGENT_D=toy\nMODELS_toy=default\nDEFAULT_MODEL_toy=default\nAGENT_PROCS_toy=claude\nagent_toy_launch() { exec "$CLAUDE_BIN" "$2"; }\n' "$WORK/bin/claude" >>"$C"
printf '# T1 · a task\n' >"$P/T1.md"
tmux new-session -d -s parallel -n A -c "$R" bash; for l in B C D; do tmux new-window -d -t parallel -n "$l" -c "$R-lanes/$(tr A-Z a-z <<<"$l")" bash; done
run() { tmux send-keys -t "parallel:$1" "${*:2}" Enter; }
quit() { run "$1" /exit; wait_for "[ \"\$(tmux display-message -p -t parallel:$1 '#{pane_current_command}')\" != claude ]" 40; sleep 0.3; }
start() { # LANE [restore]: and wait until its stub is up
  local n; n="$(cat "$HOME/log-$1" 2>/dev/null | wc -l)"
  if [ "${2:-}" = restore ]; then run "$1" "$CCP restore $1"; else run "$1" "$CCP launch $1 T1.md"; fi
  wait_for "[ \"\$(cat '$HOME/log-$1' 2>/dev/null | wc -l)\" -gt $((n)) ]" 60 || echo "(lane $1 did not start)"; }
look() { S="$("$CCP" status 2>"$WORK/err")"; E="$(<"$WORK/err")"; }
has() { grep -qF -- "$1" <<<"$S"; }
hasnt() { ! has "$1"; }
quiet() { look; ! grep -qE 'since the start|project skill' <<<"$S" && [ -z "$E" ]; }
for l in A B C D; do start "$l"; done

check "nothing changed: status says nothing" quiet
check "a launch notes names and hashes, no text" eval 'grep -q demo@shop "$ST/C.loaded" && ! grep -q description "$ST/C.loaded"'
check "another agent gets no note" [ ! -e "$ST/D.loaded" ]
skill "$CL/skills/usr" two; later "$CL/skills/usr/SKILL.md"
check "a user skill changed: Claude Code picks it up itself, so no line" quiet
enable demo@shop=true other@shop=true mine@own=true; later "$CL/settings.json"
check "settings.json written again with the same plugins: no line" quiet
base

sleep 1; inst demo=1.3 other=3.0; look
HOW="until you type /reload-plugins in the lane or it restarts (its next launch does that)"
check "a plugin updated: status names lanes, plugin, both versions and what to do" has "lanes A, B, C: plugin demo changed since the start (old 1.2, now 1.3): the lane uses the old one $HOW"
check "the plugin that did not change is not named" hasnt "plugin other"
D="$("$CCP" doctor 2>/dev/null)"
check "doctor warns with the same line" grep -qE '^warn  lanes A, B, C: plugin demo changed.*reload-plugins' <<<"$D"
"$CCP" stale-scan
check "the relay's look leaves the bar a mark" grep -q "old plugin" <<<"$("$CCP" bar B)"
check "and the dash the whole line" eval '"$CCP" dash render >/dev/null 2>&1; grep -q "plugin demo changed since the start (old 1.2, now 1.3)" "$XDG_STATE_HOME/cc-parallel/dash/index.html"'
check "no line in what goes to a phone" eval '! grep -rq "since the start" "$XDG_STATE_HOME/cc-parallel/relay" 2>/dev/null'

quit A; start A; look
check "a lane launched again is not named" has "lanes B, C: plugin demo changed"
quit B; start B restore; look
check "a lane resumed is not named" has "lane C: plugin demo changed"
rm -f -- "${ST:?}"/*.stale; tmux new-window -d -t parallel -n relay "$CCP relay"
check "a running relay marks the bar by itself" wait_for 'grep -q "old plugin" <<<"$("$CCP" bar C)"' 80
tmux kill-window -t =parallel:relay; sleep 1
sleep 1; printf '{"type":"user","message":{"content":"Reloaded: 1 plugin"},"timestamp":"%s"}\n' "$(iso 0)" >>"$HOME/t-C.jsonl"; look
check "words about a reload are not a reload" has "lane C: plugin demo changed"
printf '{"type":"system","subtype":"local_command","content":"<local-command-stdout>Reloaded: 2 plugins</local-command-stdout>","timestamp":"%s"}\n' "$(iso 0)" >>"$HOME/t-C.jsonl"
check "after /reload-plugins in the lane the line goes" quiet
"$CCP" stale-scan
check "and the bar's mark" eval '! grep -q "old plugin" <<<"$("$CCP" bar C)"'

quit C; start C; sleep 1; enable demo@shop=true other@shop=false mine@own=true; look
check "a plugin disabled is named" has "lanes A, B, C: plugin other was turned off or removed since the start: the lane still has it"
base; inst demo=1.3; look
check "a plugin uninstalled is named" has "plugin other was turned off or removed since the start"
inst demo=1.3 other=3.0 extra=0.1; enable demo@shop=true other@shop=true mine@own=true extra@shop=true; look
check "a plugin added is named" has "plugin extra was added since the start: the lane may not have it"
inst demo=1.3 other=3.0; base; inst demo=1.3 other=3.0
check "all of it put back: no line" quiet

skill "$WORK/own/plugins/mine/skills/s" two; look
check "a plugin loaded from your own folder: its files count, whatever its version" has "plugin mine changed since the start (its files; the version is the same)"
skill "$WORK/own/plugins/mine/skills/s" one; mkdir -p "$WORK/own/plugins/mine/logs"; echo x >"$WORK/own/plugins/mine/logs/a"; echo x >"$WORK/own/plugins/mine/run.log"
check "what a plugin logs in its own folder is no change" quiet
mkfifo "$WORK/own/plugins/mine/pipe" "$CL/skills/synced/acct/notes/pipe"; ln -s /dev/zero "$WORK/own/plugins/mine/zero"
# shellcheck disable=SC2034  # read in the check
a="$(date +%s)"
check "a named pipe or a device among the files: no line, and no wait" eval 'quiet && [ $(($(date +%s) - a)) -lt 12 ]'

skill "$CL/skills/synced/acct/notes" two
check "a claude.ai skill that lands as the lane starts is its own sync: no line" quiet
later "$CL/skills/synced/acct/notes/SKILL.md"; look
check "a claude.ai skill changed later: named, with what it means" has "claude.ai skill notes changed on this machine since the start: if the lane has used it already"
check "the skill that did not change is not named" hasnt "skill quiet"
D="$("$CCP" doctor 2>/dev/null)"; check "doctor notes it without a warning" grep -qE '^ok +lanes A, B, C: claude.ai skill notes' <<<"$D"
skill "$CL/skills/synced/acct/notes" one

skill "$R/.claude/skills/deploy" two; G -C "$R" commit -qam deploy; look
check "a project skill changed on main: the lanes on their own branch are named" has "lanes B, C: project skill(s) deploy changed on main"
G -C "$R-lanes/b" merge -q main 2>/dev/null; G -C "$R-lanes/c" merge -q main 2>/dev/null
check "their branches updated: no line" quiet

for bad in '{"version":2,"plugins":{"demo@shop":' '[]' '{"version":9,"plugins":[1]}' '{"version":2,"plugins":{"demo@shop":[{"v":7}],"other@shop":"x"}}'; do
  printf '%s' "$bad" >"$PL/installed_plugins.json"; check "installed_plugins.json is $bad: silence" quiet
done
rm -f -- "${PL:?}/installed_plugins.json"; check "gone: silence" quiet
inst demo=9 other=3.0; printf '{' >"$CL/settings.json"; check "settings.json broken: silence" quiet
base; inst demo=9 other=3.0; mv "$ST/C.loaded" "$WORK/keep"; look
check "a lane without a note (launched by an older version) is not named" has "lanes A, B: plugin demo changed"
printf 'x' >"$ST/C.loaded"; look; check "nor one with a broken note" eval 'has "lanes A, B: plugin demo changed" && [ -z "$E" ]'
mv "$WORK/keep" "$ST/C.loaded"; : >"$ST/C.done"; look; check "nor one that ran done: its next task starts afresh" has "lanes A, B: plugin demo changed"
printf 'STALE_CHECK=off\n' >>"$C"; check "STALE_CHECK=off: silence" quiet

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
