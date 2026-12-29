#!/usr/bin/env bash
# tests/remote-smoke.sh: lanes on another machine (docs/REMOTE.md), end to end, with a stand-in `ssh`. The "host" runs
# each command right here, as another home with its own tmux server, so everything that crosses ssh really crosses
# it: the copied script, the remote tmux session, the hooks' state, STOP files, reports, a dead host.
# Needs tmux, git and tar. Run from the repo root: bash tests/remote-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-remote.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp   # tmux socket paths are capped at ~100 bytes
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccpl.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
RTMUX="$(mktemp -d "${T%/}/ccpr.XXXX")" || { echo "no directory for the other machine's tmux server" >&2; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR
export XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
RH="$WORK/rhome"                                       # the host's home
mkdir -p "$HOME/Downloads" "$HOME/.ssh" "$RH" "$WORK/bin"
echo "a made-up key" >"$HOME/.ssh/only_here"
unset TMUX
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
wait_for() { for _ in $(seq 1 "${2:-60}"); do eval "$1" && return 0; sleep 0.25; done; return 1; }
rtmux() { TMUX_TMPDIR="$RTMUX" tmux "$@"; }           # the host's tmux server
finish() { tmux kill-server 2>/dev/null; rtmux kill-server 2>/dev/null; for s in "$TMUX_TMPDIR"/tmux-*/* "$RTMUX"/tmux-*/*; do tmux -S "$s" kill-server 2>/dev/null; done; }
trap finish EXIT; [ -n "${KEEP:-}" ] && trap "finish; echo kept \$WORK" EXIT

# The stand-in ssh: options are skipped, host "box" runs the command in $RH with the host's tmux server. While
# $WORK/down exists, or for any other host, it fails as ssh does when a host cannot be reached (exit 255).
cat >"$WORK/bin/ssh" <<EOF
#!/usr/bin/env bash
while [ \$# -gt 0 ]; do case "\$1" in -o) case "\$2" in ControlPath=*) printf '%s\n' "\${2#ControlPath=}" >>"$WORK/ctl.log" ;; esac; shift 2 ;; -p|-i|-l|-F|-J) shift 2 ;; --) shift; break ;; -*) shift ;; *) break ;; esac; done
h="\$1"; shift
printf '%s\n' "\$h" >>"$WORK/ssh.log"
if [ "\$h" != box ] || [ -e "$WORK/down" ]; then why="Connection refused"; [ -s "$WORK/down" ] && why="\$(cat "$WORK/down")"; echo "ssh: connect to host \$h port 22: \$why" >&2; exit 255; fi
cd "$RH" && exec env -u TMUX HOME="$RH" TMUX_TMPDIR="$RTMUX" sh -c "\$*"
EOF
chmod +x "$WORK/bin/ssh"

# The stub claude, as in smoke.sh: it records its arguments and every line it is sent, in its own HOME.
mkdir -p "$WORK/stub"; cp "$(command -v bash)" "$WORK/stub/claude"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$WORK/stub/claude" "$WORK/stub/claude.sh" >"$WORK/bin/claude"
cat >"$WORK/stub/claude.sh" <<'EOF'
printf '%s\n' "$@" >"$HOME/claude-args-$CC_PARALLEL_LANE"
printf '%s\n' "$PWD" >"$HOME/claude-pwd-$CC_PARALLEL_LANE"
env | grep '^CC_PARALLEL_' | sort >"$HOME/claude-env-$CC_PARALLEL_LANE"
while IFS= read -r line; do
  printf '%s\n' "$line" >>"$HOME/claude-input-$CC_PARALLEL_LANE"
  [ "$line" = "/exit" ] && exit 0
done
EOF
chmod +x "$WORK/bin/claude"
export PATH="$WORK/bin:$PATH"

# A repo, and lane E's clone on the host.
R="$WORK/repo"; git init -q -b main "$R"; git -C "$R" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
mkdir -p "$RH/lanes"; git clone -q "$R" "$RH/lanes/e"
printf 'FREE\n' >"$RH/hold.txt"
mkdir -p "$XDG_CONFIG_HOME/cc-parallel"
cat >"$XDG_CONFIG_HOME/cc-parallel/config" <<EOF
REPO="$R"
LANES="A E"
LANE_HOST_E="box"
LANE_DIR_E="$RH/lanes/e"
PROMPT_DIR="$HOME/Downloads"
POLL=1
CLAUDE_BIN="$WORK/bin/claude"
REMOTE_CLAUDE_BIN="$WORK/bin/claude"
REMOTE_HOLD_FILE="hold.txt"
EOF
S="$XDG_STATE_HOME/cc-parallel"; RL="$S/relay/log/relay.log"
RR="$RH/.local/state/cc-parallel-remote/parallel"; RS="$RR/status"; RB="$RR/bin/cc-parallel"
rhook() { printf '%s' "$2" | env HOME="$RH" CC_PARALLEL_LANE=E CC_PARALLEL_STATUS="$RS" CC_PARALLEL_CONF=/nonexistent "$RB" hook "$1"; }

out="$("$CCP" init 2>&1)"
check "init finds lane E's clone on its host" grep -q "lane E: box:$RH/lanes/e" <<<"$out"
check "init leaves the host alone otherwise (no worktree made here for E)" test ! -e "$R-lanes/e"

"$CCP" up >/dev/null
check "up gives lane E a local window" bash -c "tmux list-windows -t parallel -F '#{window_name}' | grep -qx E"
check "up makes lane E's tmux session on the host" wait_for "rtmux has-session -t =parallel-lane-E 2>/dev/null"
check "lane E's window attaches to it (the wall sees the host's session)" wait_for "[ \"\$(TMUX_TMPDIR='$RTMUX' tmux list-clients -t parallel-lane-E 2>/dev/null | grep -c '')\" -ge 1 ]"
check "up starts the relay" wait_for "[ -f '$S/relay/log/heartbeat' ]"

printf '# T1 · remote task\nDo it there.\n' >"$HOME/Downloads/t1.md"
"$CCP" queue E t1.md opus task >/dev/null
check "a queued launch starts Claude Code on the host" wait_for "[ -f '$RH/claude-args-E' ]" 80
check "it runs in lane E's directory there" grep -qx "$RH/lanes/e" "$RH/claude-pwd-E"
check "the task file was copied to the host's prompt dir" cmp -s "$HOME/Downloads/t1.md" "$RH/Downloads/t1.md"
check "the kickoff names the host's copy" grep -q "\[T1 · lane E\] Read $RH/Downloads/t1.md" "$RH/claude-args-E"
check "the relay copied cc-parallel to the host" cmp -s "$CCP" "$RB"
check "the secret file rules go along, without this machine's key names" bash -c "grep -q 'Read(~/.aws/' '$RH/claude-args-E' && ! grep -q 'only_here' '$RH/claude-args-E'"
check "the hooks run the host's copy" grep -q "$RB hook working" "$RH/claude-args-E"
check "the kickoff's done runs the host's copy" grep -q "$RB done T1" "$RH/claude-args-E"
check "the session's environment names the lane and the host's state" bash -c "grep -qx 'CC_PARALLEL_LANE=E' '$RH/claude-env-E' && grep -qx 'CC_PARALLEL_STATUS=$RS' '$RH/claude-env-E' && grep -qx 'CC_PARALLEL_REMOTE=1' '$RH/claude-env-E'"
check "the relay logs the launch on the host" grep -q "SENT E-.*launched E t1.md opus task on box" "$RL"
check "the label is set here" grep -qx 'Opus 5.5 · T1 remote task' "$S/status/E.label"
wait_for "[ \"\$(TMUX_TMPDIR='$RTMUX' tmux display-message -p -t =parallel-lane-E: '#{pane_current_command}')\" = claude ]"

# The hooks write the host's status/; the relay pulls it.
mkdir -p "$RH/.claude/projects/x"; cp "$ROOT/tests/fixtures/transcript/0b9c7f1e-1111-4a2b-9c3d-000000000001.jsonl" "$RH/.claude/projects/x/s1.jsonl"
rhook working "{\"session_id\":\"s1\",\"transcript_path\":\"$RH/.claude/projects/x/s1.jsonl\"}"
check "a hook on the host shows here: working" wait_for "grep -q '^working ' '$S/status/E' 2>/dev/null"
check "the session id comes over (for restore)" wait_for "grep -qx s1 '$S/status/E.session' 2>/dev/null"
rhook idle '{"session_id":"s1"}'
check "... and idle" wait_for "grep -q '^idle ' '$S/status/E'"
check "the state change is logged" wait_for "grep -q 'STATE E working -> idle' '$RL'"
check "status counts the lane's tokens on the host" bash -c "'$CCP' status | grep -E '^  E ' | grep -q 'T1 opus running' && ! '$CCP' status | grep -E '^  E ' | grep -q ' 0/0/0\$'"
check "status names the lane's host and directory" bash -c "'$CCP' status | grep -E '^E ' | grep -q 'box:$RH/lanes/e'"
check "status says the host is up" bash -c "'$CCP' status | grep -q '^host:   box up (lanes: E)'"

# A relay line: the file goes to the host first, and the text names that copy.
printf 'A ruling.\n' >"$HOME/Downloads/r1.md"
"$CCP" send E r1.md >/dev/null
check "send types into the session on the host, naming the host's copy" wait_for "grep -q 'Read $RH/Downloads/r1.md whole (sha256 starts' '$RH/claude-input-E' 2>/dev/null"

# A STOP file on the host: mirrored here, so the lane shows STOP and its questions can be read here.
mkdir -p "$RH/lanes/e/target/t1-scratch/drafts"; printf 'Q1: which?\n' >"$RH/lanes/e/target/t1-scratch/drafts/STOP_QUESTIONS.md"
check "a STOP file on the host shows here" wait_for "'$CCP' status | grep -E '^E ' | grep -q STOP"
check "its text is mirrored" wait_for "grep -qx 'Q1: which?' '$S/remote/lanes/E/target/t1-scratch/drafts/STOP_QUESTIONS.md' 2>/dev/null"
rm -rf "$RH/lanes/e/target"

# A report written on the host comes back to PROMPT_DIR; a file PROMPT_DIR has of its own is never overwritten.
printf 'local\n' >"$HOME/Downloads/own.md"; sleep 1
printf 'decoy\n' >"$HOME/decoy.md"   # a *.md where the relay runs: the pull globs must not expand here
printf 'remote\n' >"$RH/Downloads/own.md"; printf '# T1 report\n' >"$RH/Downloads/T1_REPORT.md"
check "a report written on the host is copied back" wait_for "grep -qx '# T1 report' '$HOME/Downloads/T1_REPORT.md' 2>/dev/null" 80
check "the copy is logged" wait_for "grep -q 'PULL box:$RH/Downloads/T1_REPORT.md' '$RL'"
check "PROMPT_DIR's own file wins" grep -qx local "$HOME/Downloads/own.md"
printf '# T1 report, v2\n' >"$RH/Downloads/T1_REPORT.md"
check "a report updated on the host is copied again" wait_for "grep -qx '# T1 report, v2' '$HOME/Downloads/T1_REPORT.md'" 80
check "the task file sent there is not copied back over this one" bash -c "! grep -q 'PULL box:.*t1.md' '$RL'"

# done on the host: comes over once, arms the follow-on, and is not pulled again once used.
printf '# T2 · next\n' >"$HOME/Downloads/t2.md"
"$CCP" queue E t2.md sonnet task --after-done >/dev/null
check "a follow-on waits for done" wait_for "grep -q 'HOLD E-.*has not run cc-parallel done' '$RL'"
env HOME="$RH" CC_PARALLEL_REMOTE=1 CC_PARALLEL_LANE=E CC_PARALLEL_STATUS="$RS" CC_PARALLEL_CONF=/nonexistent "$RB" "done" T1 >/dev/null
check "done on the host (no config there) arms the follow-on here" wait_for "grep -q 'DONE E: armed' '$RL'"
check "the follow-on ends the session on the host with /exit and launches" wait_for "grep -qx sonnet '$RH/claude-args-E' 2>/dev/null" 80
check "the /exit reached the session on the host" grep -qx /exit "$RH/claude-input-E"
check "the kickoff is T2's" grep -q 'T2 · lane E' "$RH/claude-args-E"
sleep 3
check "the used done is not pulled again" test ! -e "$S/status/E.done"
check "the launch cleared the host's done" test ! -e "$RS/E.done"
check "sprints.log closed T1 as done" grep -q ' E T1 opus task done ' "$S/status/sprints.log"

# The host's hold file (REMOTE_HOLD_FILE): HOLD holds launches there.
printf 'HOLD\n' >"$RH/hold.txt"
printf '# T3 · held there\n' >"$HOME/Downloads/t3.md"
"$CCP" queue E t3.md opus task --exit >/dev/null
check "HOLD in the host's hold file holds the launch" wait_for "grep -q 'HOLD E-.*host hold (box:hold.txt says HOLD)' '$RL'"
check "... and sends no /exit" test "$(grep -c '^/exit$' "$RH/claude-input-E")" -eq 1
printf 'FREE\n' >"$RH/hold.txt"
check "FREE lets it go" wait_for "grep -q 'T3 · lane E' '$RH/claude-args-E' 2>/dev/null" 80

# The host goes away: noted once, shown as offline, launches wait; back again, they go.
touch "$WORK/down"
check "a host that cannot be reached is logged" wait_for "grep -q 'HOST box down' '$RL'"
check "status shows the lane offline" wait_for "'$CCP' status | grep -E '^E ' | grep -q OFFLINE"
check "status says the host is down" bash -c "'$CCP' status | grep -q '^host:   box DOWN'"
check "the status line says offline" bash -c "'$CCP' bar E | grep -q offline"
printf '# T4 · after the outage\n' >"$HOME/Downloads/t4.md"
"$CCP" queue E t4.md opus task --exit >/dev/null
check "a launch for it is held" wait_for "grep -q \"HOLD E-.*lane E's host box cannot be reached\" '$RL'"
check "the relay keeps polling while the host is down" bash -c "a=\$(cat '$S/relay/log/heartbeat'); sleep 3; [ \"\$(cat '$S/relay/log/heartbeat')\" != \"\$a\" ]"
check "the host is logged down once" test "$(grep -c 'HOST box down' "$RL")" -eq 1
rm -f "$WORK/down"
check "back up: logged" wait_for "grep -q 'HOST box up' '$RL'"
check "back up: the held launch goes" wait_for "grep -q 'T4 · lane E' '$RH/claude-args-E' 2>/dev/null" 80

# The host reboots (its tmux server goes) and so does this machine: up resumes the session on the host.
rhook working "{\"session_id\":\"s4\",\"transcript_path\":\"$RH/.claude/projects/x/s1.jsonl\"}"
wait_for "grep -qx s4 '$S/status/E.session' 2>/dev/null"
rtmux kill-server; tmux kill-server; sleep 1
rm -f "$RH/claude-args-E"
"$CCP" up >/dev/null
check "after both reboot, up resumes lane E's session on the host" wait_for "grep -qx -- --resume '$RH/claude-args-E' 2>/dev/null" 80
check "... that very session" grep -qx s4 "$RH/claude-args-E"
check "... with its model" grep -qx opus "$RH/claude-args-E"
rm -f "$RH/claude-args-E"
tmux kill-window -t "=parallel:E" 2>/dev/null; "$CCP" up >/dev/null
check "a lost window over a live host session just reattaches (no second session)" bash -c "sleep 2; [ ! -e '$RH/claude-args-E' ] && TMUX_TMPDIR='$RTMUX' tmux has-session -t =parallel-lane-E"

# A local lane beside it still works as ever.
printf '# T9 · local\n' >"$HOME/Downloads/t9.md"
"$CCP" queue A t9.md opus task >/dev/null
check "a local lane launches as before" wait_for "[ -f '$HOME/claude-args-A' ]" 80
check "... with this machine's paths" grep -q "Read $HOME/Downloads/t9.md" "$HOME/claude-args-A"

out="$("$CCP" doctor 2>&1)"
check "doctor reaches the host" grep -q '^ok    host box: reachable over ssh' <<<"$out"
# ssh binds <ControlPath with %C expanded (40)>.<17 random chars>: it must fit a unix socket path (~104 bytes).
check "the shared-connection socket path fits a unix socket" bash -c "[ -s '$WORK/ctl.log' ] && awk '{ p=\$0; sub(/%C\$/, \"\", p); if (length(p) + 40 + 18 > 104) bad=1 } END { exit bad }' '$WORK/ctl.log'"
check "doctor finds lane E's checkout there" grep -q "^ok    lane E: box:$RH/lanes/e is a git checkout" <<<"$out"
check "doctor finds the host's copy is this cc-parallel" grep -q '^ok    host box: its cc-parallel is this one' <<<"$out"
if grep -q 'lane E:.*does not exist' <<<"$out"; then no "doctor looks for lane E's directory on this machine"; else ok "doctor does not look for lane E's directory on this machine"; fi
echo "No route to host" >"$WORK/down"; out="$("$CCP" doctor 2>&1)"; rm -f "$WORK/down"
check "doctor says a host that does not answer is off the network, not a key problem" grep -q '^FAIL  host box: ssh cannot reach it: the host does not answer on the network' <<<"$out"

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
