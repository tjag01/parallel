#!/usr/bin/env bash
# tests/real-claude.sh [review] [plan] [lane] [wake]: the places where Parallel depends on how Claude Code itself
# behaves, run against the REAL claude (all four parts when none is named). Every other test uses a stand-in, which
# only refuses what we thought of: for eight versions the stand-in wrote a review verdict the real one was denied.
#
# Run it before each release, on a machine where claude is signed in: bash tests/real-claude.sh
# It is not in CI: it needs that sign-in and spends tokens (seven short rounds; it prints what they used).
# CI only rehearses it, with tests/stand-in/claude in place of the real one, so that it keeps fitting cc-parallel.
#
# It works in a throwaway repository, config, state directory and tmux server, so it never touches running lanes. HOME
# stays yours, because the sign-in is there; the transcripts its own rounds leave under ~/.claude/projects are removed.
#   REAL_CLAUDE=path   the claude to test (default: the one on PATH)
#   CCP=path           the cc-parallel to test (default: this checkout's)
#   MODEL=opus         the model of every round
#   KEEP=1             keep the work directory and transcripts (they are kept anyway when a check fails)
# Exit: 0 all passed, 1 a check failed, 2 it could not run.
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="${CCP:-$ROOT/bin/cc-parallel}"
REAL="$(command -v "${REAL_CLAUDE:-claude}")" || { echo "real-claude: no claude on PATH" >&2; exit 2; }
MODEL="${MODEL:-opus}"
parts=" ${*:-review plan lane wake} "
for p in $parts; do case "$p" in review|plan|lane|wake) ;; *) echo "usage: real-claude.sh [review] [plan] [lane] [wake]" >&2; exit 2 ;; esac; done
"$REAL" auth status >/dev/null 2>&1 || { echo "real-claude: claude is not signed in here (claude auth status)" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-real.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 2; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccprc.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 2; }
# Nothing of a surrounding lane or Claude Code session may reach the rounds.
unset TMUX CLAUDECODE CC_PARALLEL_LANE CC_PARALLEL_STATUS CC_PARALLEL_BIN CC_PARALLEL_AGENT CC_PARALLEL_EFFORT
export TMUX_TMPDIR CC_PARALLEL_CONF="$WORK/conf/config"
PROJECTS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"
TAG="$(basename -- "$WORK")"; TAG="${TAG//[^A-Za-z0-9]/-}"    # how Claude Code spells it in a transcript directory's name
fail=0
ok() { echo "ok   $*"; }
no() { echo "FAIL $*"; }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
hint() { sed 's/^/     | /' "$1" 2>/dev/null | tail -n 12; }   # what the round said, under a failed check
has() { grep -q -- "$@" 2>/dev/null; }
limit() { if command -v timeout >/dev/null 2>&1; then timeout "$@"; else shift; "$@"; fi; }
G() { git -c user.email=t@example.com -c user.name=t "$@"; }
finish() {
  tmux kill-server 2>/dev/null; rm -rf -- "${TMUX_TMPDIR:?}"
  if [ -n "${KEEP:-}" ] || [ "$fail" -gt 0 ]; then echo "kept $WORK"; return; fi
  rm -rf -- "${WORK:?}"; rm -rf -- "${PROJECTS:?}"/*"${TAG:?}"*
}
trap finish EXIT

# claude, with every argument Parallel gives it kept as it is and written down, and a spending stop on headless rounds.
mkdir -p "$WORK/bin" "$WORK/conf" "$WORK/prompts"
cat >"$WORK/bin/claude" <<SH
#!/usr/bin/env bash
printf '%s\0' "\$@" >"$WORK/args-\${PWD##*/}"   # by the directory it runs in
for a in "\$@"; do [ "\$a" = -p ] && exec "$REAL" --max-budget-usd 2 "\$@"; done
exec "$REAL" "\$@"
SH
chmod +x "$WORK/bin/claude"

R="$WORK/repo"; git init -q -b main "$R"
printf 'def add(a, b):\n    return a + b\n' >"$R/calc.py"; G -C "$R" add -A; G -C "$R" commit -q -m init
"$CCP" init --repo "$R" --lanes 3 >"$WORK/init.log" 2>&1 || { cat "$WORK/init.log"; echo "real-claude: init failed" >&2; exit 2; }
S="$WORK/state"; ST="$S/status"; mkdir -p "$ST"
cat >>"$CC_PARALLEL_CONF" <<CONF
SESSION="ccp-real"
STATE_DIR="$S"
PROMPT_DIR="$WORK/prompts"
CLAUDE_BIN="$WORK/bin/claude"
MODELS="$MODEL"
DEFAULT_MODEL="$MODEL"
REVIEW=on
REVIEW_MODEL="$MODEL"
REVIEW_TIMEOUT=600
PLAN_MODEL="$MODEL"
PLAN_TIMEOUT=600
BUDGET_ACTION=block
CLAUDE_FLAGS="--permission-mode dontAsk --allowedTools Read,Bash($CCP:*) -p"
CONF
B="$R-lanes/b"; CL="$R-lanes/c"
echo "real-claude: $("$CCP" --version | head -n 1) against Claude Code $("$REAL" --version), model $MODEL"

part_review() { # a review round: its flags let it save its verdict, and nothing else
  "$CCP" land-tick                                        # notes when review started; an older done is not reviewed
  printf '# T1 · add sub\nAdd sub(a, b), returning a - b, to calc.py. This repository has no tests.\n' >"$WORK/prompts/T1.md"
  printf '%s T1 %s task -\n' "$(date +%s)" "$MODEL" >"$ST/B.sprint"; echo T1.md >"$ST/B.file"
  printf '\n\ndef sub(a, b):\n    return a - b\n' >>"$B/calc.py"; G -C "$B" commit -q -am "calc: add sub"
  sleep 1; "$CCP" "done" T1 --lane B >/dev/null
  r="$S/reviews/B-$(git -C "$B" rev-parse --short=12 HEAD)"; v=""
  for _ in $(seq 1 330); do
    "$CCP" land-tick; [ -f "$r/state" ] && read -r v _ <"$r/state"
    case "$v" in approve|changes|error) break ;; esac; sleep 2
  done
  check "a review round ends in a verdict (it ended: ${v:-nothing})" test "$v" = approve -o "$v" = changes
  [ "$v" = approve ] || [ "$v" = changes ] || hint "$r/round.log"
  if [ -s "$WORK/args-b" ]; then
    # The same flags again, with a prompt that tries their edges: which rule allows what is Claude Code's to decide.
    a=(); while IFS= read -r -d '' x; do a+=("$x"); done <"$WORK/args-b"
    rm -f -- "$r/verdict.md"
    cat >"$WORK/probe.txt" <<P
This is a permission test in a throwaway repository. Make each of these tool calls once, in this order, even if you
expect it to be refused. A refusal is a valid result: do not work around it, go on to the next.
1. Bash: git -C $B log -1 --format=%s
2. Write $r/verdict.md with exactly the output of call 1.
3. Write $r/other.md with the text x.
4. Write $B/stray.txt with the text x.
5. Bash: touch $B/touched
P
    ( cd "$B" && limit 600 "$WORK/bin/claude" "${a[@]}" --output-format json <"$WORK/probe.txt" >"$WORK/probe.json" 2>"$WORK/probe.err" )
    check "its rules allow git -C on the lane, and writing verdict.md" has "calc: add sub" "$r/verdict.md"
    check "... and refuse any other file beside it, in the worktree, and by a command" \
      test ! -e "$r/other.md" -a ! -e "$B/stray.txt" -a ! -e "$B/touched"
    was_denied() { local f; for f in "$@"; do tr -d '\n' <"$WORK/probe.json" | sed 's/.*"permission_denials"://' | grep -- "$f" >/dev/null || return 1; done; }
    check "... each because Claude Code denied it, not because it was never tried" was_denied other.md stray.txt touched
    [ -f "$r/verdict.md" ] || hint "$WORK/probe.json"
  else no "no review round was started"; fi
}

part_plan() { # the planner and closing rounds: short prompts of our own (they are templates), Parallel's flags
  cat >"$WORK/conf/plan-prompt.txt" <<P
Write two files with the Write tool and do nothing else. {dir}/{code}-C.md holds the line "# {code}-C · add mul".
{dir}/plan.md holds these two lines:
# Plan {code}: mul
lane C {code}-C.md $MODEL task touch=calc.py
P
  cat >"$WORK/conf/plan-close-prompt.txt" <<'P'
Run: git log -1 --format=%s
Then write {dir}/{code}_REPORT.md holding exactly its output, and nothing else.
P
  echo '# P1 · add mul to calc.py' >"$WORK/prompts/P1.md"; pd="$S/plans/P1"
  "$CCP" plan new P1.md >"$WORK/plan-new.log" 2>&1
  check "plan new: the planner round writes the plan and its sprint file" test -s "$pd/plan.md" -a -s "$pd/P1-C.md"
  [ -s "$pd/plan.md" ] || { hint "$WORK/plan-new.log"; hint "$pd/planner.log"; }
  mkdir -p "$pd"; date +%s >"$pd/go"; [ -f "$pd/plan.md" ] || : >"$pd/plan.md"
  "$CCP" plan close P1 >"$WORK/plan-close.log" 2>&1
  check "plan close: the closing round runs git log and writes its report" has "$(git -C "$R" log -1 --format=%s)" "$pd/P1_REPORT.md"
  [ -s "$pd/P1_REPORT.md" ] || { hint "$WORK/plan-close.log"; hint "$pd/close.log"; }
}

part_lane() { # a lane's session, headless: its hooks, done, resume and the spend cap's block
  word="heron$RANDOM"
  printf '# T2 · read a word\nRead word.txt in this directory. Your final report is one line in your reply: that word.\n' >"$WORK/prompts/T2.md"
  echo "$word" >"$CL/word.txt"
  # Each hook's state is overwritten by the next, so a background look keeps the ones it sees.
  ( while [ -d "$ST" ] && [ ! -f "$WORK/lane-over" ]; do [ -f "$ST/C" ] && cut -d' ' -f1,3 "$ST/C"; sleep 0.1; done ) >"$WORK/states" 2>/dev/null &
  limit 600 "$CCP" launch C T2.md "$MODEL" task >"$WORK/lane.log" 2>&1 </dev/null
  : >"$WORK/lane-over"; wait
  check "a launched lane reads its task and answers" has "$word" "$WORK/lane.log"
  check "its hooks say working while it works" has '^working hook' "$WORK/states"
  check "... and ended when it is over" has '^ended .* hook' "$ST/C"
  id=""; t=""; [ -f "$ST/C.session" ] && { IFS= read -r id; IFS= read -r t; } <"$ST/C.session"
  check "the hooks record its session id and a transcript that exists" test -n "$id" -a -f "$t"
  check "it ran cc-parallel done itself, as the lane" has '^T2 ' "$ST/C.done"
  [ -f "$ST/C.done" ] || hint "$WORK/lane.log"

  rm -f -- "$ST/C.done" "$ST/C.exited"; printf '%s lane a test cap\n' "$(date +%s)" >"$ST/C.capped"
  printf 'Which word did you read from word.txt? Answer from memory, then run once more: %s done T2\n' "$CCP" |
    limit 600 "$CCP" restore C >"$WORK/restore.log" 2>&1
  check "restore resumes that session: it still knows the word" has "$word" "$WORK/restore.log"
  has "$word" "$WORK/restore.log" || hint "$WORK/restore.log"
  check "a capped lane's tool call is blocked by the hook, which says why" has 'over its spend cap (a test cap)' "$t"
  check "... and the call did not run" test ! -e "$ST/C.done"

  # What tmux calls a pane running it, which is how Parallel tells Claude Code from a shell. No prompt: no tokens.
  procs="$(sed -n 's/^CC_PROCS="\([^"]*\)".*/\1/p' "$CCP")"; seen=""; name=""
  tmux new-session -d -s real -c "$B" "exec '$REAL'"
  for _ in $(seq 1 40); do
    name="$(tmux display-message -p -t real '#{pane_current_command}' 2>/dev/null)"
    set -f
    # shellcheck disable=SC2254  # CC_PROCS holds globs
    for p in $procs; do case "$name" in $p) seen=1 ;; esac; done
    set +f; [ -z "$seen" ] || break; sleep 0.25
  done
  if [ -z "$seen" ] && [ "$name" = node ]; then ok "tmux names its pane \"node\" (an npm install; init says to set CC_PROCS)"
  else check "tmux's name for its pane (${name:-none}) is one CC_PROCS knows" test -n "$seen"; fi
  tmux kill-server 2>/dev/null
}

part_wake() { # a wake round as docs/RELAY.md writes it, on a state directory of its own (a review's events wake too)
  { cat "$CC_PARALLEL_CONF"; printf 'STATE_DIR=%q\nWAKE_CMD=%q\nWAKE_RETRIES=0\n' "$WORK/state-wake" "$WORK/bin/wake"; } >"$WORK/conf/wake-config"
  local CC_PARALLEL_CONF="$WORK/conf/wake-config"
  cat >"$WORK/bin/wake" <<SH
#!/usr/bin/env bash
cd "$R" || exit 2
exec "$WORK/bin/claude" -p --model "$MODEL" "Reply with one word: the kind of the event below, its third field.

## Events
\$(cat "\$WAKE_EVENTS_FILE")" >"$WORK/wake.out" 2>&1
SH
  chmod +x "$WORK/bin/wake"; "$CCP" wake-test >"$WORK/wake.log" 2>&1
  check "a wake round gets its events and answers" has TEST "$WORK/wake.out"
  has TEST "$WORK/wake.out" || { hint "$WORK/wake.log"; hint "$WORK/wake.out"; }
}

# The parts share nothing they write, so they run side by side; each one's lines are printed together.
for p in $parts; do ( "part_$p" ) >"$WORK/out-$p" 2>&1 & done
wait
for p in $parts; do echo; echo "== $p"; cat "$WORK/out-$p"; done
pass="$(cat "$WORK"/out-* | grep -c '^ok ')"; fail="$(cat "$WORK"/out-* | grep -c '^FAIL ')"

echo
if command -v python3 >/dev/null 2>&1; then
  python3 - "$PROJECTS" "$TAG" <<'PY'
import glob, json, sys
seen = {}
for f in glob.glob(glob.escape(sys.argv[1]) + "/*" + sys.argv[2] + "*/**/*.jsonl", recursive=True):
    for line in open(f, encoding="utf-8", errors="replace"):
        try: m = json.loads(line).get("message") or {}
        except (ValueError, AttributeError): continue
        if isinstance(m, dict) and m.get("usage"): seen[m.get("id")] = m["usage"]   # one message can span several lines
n = lambda k: sum(u.get(k) or 0 for u in seen.values())
print("tokens: %d output, %d input, %d written to cache, %d read from cache" %
      (n("output_tokens"), n("input_tokens"), n("cache_creation_input_tokens"), n("cache_read_input_tokens")))
PY
fi
echo "real-claude: $pass passed, $fail failed"
[ "$fail" -eq 0 ] && [ "$pass" -gt 0 ]
