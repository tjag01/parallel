#!/usr/bin/env bash
# tests/bottleneck-smoke.sh: cc-parallel bottleneck, on a made-up history of three lanes with known hours: tests and builds
# read from transcripts, a pause for an answer, one ended by a background job, a usage limit, a launch held by the
# machine hold and one by review, time with nothing queued, the relay off; and that it writes nothing.
# Needs git and python3. Run from the repo root: bash tests/bottleneck-smoke.sh
# shellcheck disable=SC2016  # the $ in single quotes is for the inner bash
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-bn.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads"
unset TMUX CLAUDE_CONFIG_DIR
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
if [ -n "${KEEP:-}" ]; then trap 'echo "kept $WORK"' EXIT; else trap 'rm -rf -- "$WORK"' EXIT; fi

R="$WORK/repo"; git init -q -b main "$R"; printf 'x\n' >"$R/f"
git -C "$R" add -A && git -C "$R" -c user.email=t@example.com -c user.name=t commit -q -m init
"$CCP" init --repo "$R" --lanes 3 >/dev/null
S="$WORK/state"; mkdir -p "$S/status" "$S/relay/log"
printf 'STATE_DIR=%q\nSESSION=no-such-session\nWORKTREE_ROOT=%q\nHOLD_FILE=%q\n' "$S" "$WORK/lanes" "$WORK/machine-hold.txt" >>"$XDG_CONFIG_HOME/cc-parallel/config"
"$CCP" bottleneck >"$WORK/empty" 2>&1
check "no history: says so" grep -q "no lane had a task on record" "$WORK/empty"

# The history, in minutes before now. Lane A (the main checkout): a task of 200 min, then 100 waiting. Lane B: 300 min.
python3 -I - "$S" "$HOME/.claude/projects" "$R" "$WORK/lanes/b" <<'PY'
import json, os, re, sys, time
S, P, R, B = sys.argv[1:]
now = int(time.time()); at = lambda m: now - m * 60
iso = lambda t: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t)); st = lambda t: time.strftime("%Y%m%dT%H%M%S", time.gmtime(t))
n = 0
def rec(out, m, kind, content, **x):
    global n; n += 1
    msg = {"role": kind, "content": content}
    if kind == "assistant": msg["stop_reason"] = x.pop("stop", "tool_use")
    out.append(json.dumps(dict({"type": kind, "uuid": "u%d" % n, "timestamp": iso(at(m)), "message": msg}, **x), separators=(",", ":")))
def bash(out, m0, m1, cmd, bg=False):
    i = "t%d" % n
    rec(out, m0, "assistant", [{"type": "tool_use", "id": i, "name": "Bash", "input": {"command": cmd}}])
    rec(out, m1, "user", [{"type": "tool_result", "tool_use_id": i, "content": "ok"}]); return i
def say(out, m, text="done", **x): rec(out, m, "assistant", [{"type": "text", "text": text}], stop="end_turn", **x)
def write(d, name, out):
    p = os.path.join(P, re.sub(r"[^A-Za-z0-9]", "-", d)); os.makedirs(p, exist_ok=True); open(os.path.join(p, name), "w").write("\n".join(out) + "\n")
a = []
rec(a, 300, "user", "do T1")                                  # 300-290 work, 290-250 tests, 250-240 work
bash(a, 290, 250, "cd x && cargo test --workspace")
i = bash(a, 240, 240, "cargo build --release")                # in the background; the lane ends its turn: 240-210 build
say(a, 240)
rec(a, 210, "user", "<task-notification>\n<tool-use-id>%s</tool-use-id></task-notification>" % i)
say(a, 200)                                                   # 210-200 work, 200-140 stopped for an answer
rec(a, 140, "user", "go on")
say(a, 100)                                                   # 140-100 work, then done
write(R, "a.jsonl", a)
other = []; rec(other, 90, "user", "not a lane"); say(other, 10); write(R, "other.jsonl", other)
b = []
rec(b, 300, "user", "do T2")                                  # 300-270 work, 270-240 a usage limit, 240-230 work, 230-210 the hold
say(b, 270, "You've hit your session limit · resets 3pm", isApiErrorMessage=True)
rec(b, 240, "user", "go on")
bash(b, 230, 210, "until grep -q FREE ~/machine-hold.txt; do sleep 60; done")
say(b, 200)                                                   # 210-200 work, then done: 200-150 nothing queued
rec(b, 100, "user", "do T3"); bash(b, 60, 20, "make release"); say(b, 20)   # 100-60 work, 60-20 build, 20-0 an answer
write(B, "b.jsonl", b)
# Lane C, a task still open: REPL and Poll, a loop on a commit's marker, a sleep inside a call, then a pause note.
c = []
def poll(m0, m1, code, k):
    rec(c, m0, "assistant", [{"type": "tool_use", "id": "r%d" % k, "name": "REPL", "input": {"code": code}}])
    rec(c, m0, "user", [{"type": "tool_result", "tool_use_id": "r%d" % k, "content": "(dispatched #%d)" % k}])
    rec(c, m0, "assistant", [{"type": "tool_use", "id": "p%d" % k, "name": "Poll", "input": {}}])
    rec(c, m1, "user", [{"type": "tool_result", "tool_use_id": "p%d" % k, "content": [{"type": "text", "text": '<event kind="repl-eval" eval="%d" ms="1" status="settled">' % k}]}])
rec(c, 300, "user", "do T4")
poll(290, 260, "await $`cargo nextest run`", 1); poll(260, 240, "await $`cargo clippy`", 2)   # 300-290 work, 30 tests, 20 build
bash(c, 240, 220, "timeout 85 bash -c 'until grep -q COMMIT_RC= x.log; do sleep 5; done'; cat /proc/loadavg")   # 20 landing
bash(c, 220, 170, "cargo test")                               # asleep 210-190: 30 tests, 20 off
say(c, 170); rec(c, 169, "user", "an automatic note"); say(c, 168)
rec(c, 100, "user", "This session is being continued", isCompactSummary=True)
rec(c, 90, "user", "wake up", turnOrigin="scheduled"); say(c, 80)
write(sys.argv[4][:-1] + "c", "c.jsonl", c)
review = []; rec(review, 70, "user", "review this", entrypoint="sdk-cli"); say(review, 30, entrypoint="sdk-cli"); write(sys.argv[4][:-1] + "c", "r.jsonl", review)
s = os.path.join(S, "status")
open(s + "/sprints.log", "w").write("%d A T1 opus sprint done %d 1 1 1 1 -\n%d B T2 opus sprint done %d 1 1 1 1 -\n" % (at(100), at(300), at(200), at(300)))
open(s + "/A.sprint", "w").write("")
open(s + "/C.sprint", "w").write("%d T4 opus sprint -\n" % at(300))
open(s + "/B.sprint", "w").write("%d T3 opus sprint -\n" % at(100))
qb, qa = "B-%s-launch.txt" % st(at(150)), "A-%s-launch.txt" % st(at(90))
log = [(400, "START relay 0 (pid 1)"), (300, "STATE A starting -> working"), (150, "HOLD %s: machine hold (x says HOLD)" % qb), (150, "MACHINE HOLD: x"),
       (100, "REVIEW A: T1 0123abcd queued (round 1, 1 commit(s), by round)"), (100, "MACHINE FREE"), (100, "SENT %s: launched B T3.md opus sprint" % qb),
       (90, "HOLD %s: lane A's finished work (T1 0123abcd) is in review (running)" % qa), (60, "REVIEW A: T1 0123abcd approve (round 1, by round opus)"),
       (60, "REJECT %s: bad" % qa), (50, "EXIT relay (pid 1)"), (30, "START relay 0 (pid 2)"),
       (299, "HOLD C-%s-launch.txt: lane C has not run cc-parallel done" % st(at(299))), (95, "HOLD A-%s-launch.txt: lane A still running Claude Code" % st(at(95))),
       (190, "RESUME after 1200s without a poll"), (171, "SENT C-%s-relay.txt: typed into C (ALL_FINISH_THEN_STOP.md 01234567)" % st(at(171))),
       (169, "SENT C-%s-relay.txt: typed into C (T4_REBASE_1-C.md 01234567)" % st(at(169))), (1, "GC start"),
       (25, "HOLD A-%s-launch.txt: lane A still running Claude Code" % st(at(25))), (15, "WITHDRAW A-%s-launch.txt: taken back by hand, T8.md: not now" % st(at(25)))]
open(S + "/relay/log/relay.log", "w").write("".join("%s %s\n" % (iso(at(m)), x) for m, x in sorted(log, key=lambda x: -x[0])))
PY
sum0="$(find "$S" "$HOME" -type f -exec cksum {} + | sort)"
"$CCP" bottleneck --json >"$WORK/j" 2>"$WORK/err" || cat "$WORK/err"
mins() { # LANE KIND MINUTES: the lane's time of that kind, within a minute
  python3 -I -c 'import json, sys; j = json.load(open(sys.argv[1])); v = j["lanes"][sys.argv[2]].get(sys.argv[3], 0) / 60
if abs(v - int(sys.argv[4])) > 1: sys.exit("got %.1f min of %s" % (v, sys.argv[3]))' "$WORK/j" "$@"
}
check "a foreground cargo test is tests" mins A test 40
check "a pause a background build ended is building" mins A build 30
check "a pause a prompt ended is waiting for an answer" mins A answer 50
check "the lane's own work" mins A work 60
check "a launch held by the review gate is review" mins A review 30
check "the relay off is set apart" mins A off 40
check "after done with nothing queued is no task (and a session no launch began is not the lane's)" mins A task 40
check "a usage limit" mins B limit 30
check "a loop on the hold file, and a launch held by it, are the machine" mins B machine 70
check "a build, less the machine down and up within it" mins B build 20
check "B: nothing queued" mins B task 40
check "B: still stopped now" mins B answer 20
check "REPL and Poll: the time is the eval's, and a sleep inside a call is taken out" mins C test 60
check "Poll on a build" mins C build 20
check "a loop on a commit's marker is landing, though it prints the load" mins C land 20
check "asleep, and the relay off" mins C off 40
check "a pause its own timer ended (a compaction meanwhile ends nothing)" mins C job 78
check "after a note that says stop, a pause is the note's; the relay's own notes and a review round change nothing" mins C note 61
check "a launch taken out of the inbox by hand holds nothing; one taken back with withdraw does until then" mins A start 10
check "every minute of a lane is counted once" python3 -I -c 'import json, sys; j = json.load(open(sys.argv[1]))
sys.exit(any(abs(sum(v.values()) - 18000) > 90 for v in j["lanes"].values()))' "$WORK/j"
"$CCP" bottleneck >"$WORK/t" 2>&1; "$CCP" bottleneck --md --lane B >"$WORK/m" 2>&1
check "text: names the biggest wait and what helps" grep -q "^biggest wait: finished, nothing queued for it, .*What helps: queue more tasks" "$WORK/t"
check "text: review time after done" grep -q "review: done to verdict: 1, median 40m00s" "$WORK/t"
check "md: tables, one lane" bash -c 'grep -q "^| WHAT | TIME" "$1" && grep -q "^| B |" "$1" && ! grep -q "^| A |" "$1"' _ "$WORK/m"
check "a bad --days is refused" bash -c '! "$1" bottleneck --days x 2>/dev/null' _ "$CCP"
check "it wrote nothing" [ "$sum0" = "$(find "$S" "$HOME" -type f -exec cksum {} + | sort)" ]
echo; echo "$pass passed, $fail failed"; [ "$fail" = 0 ]
