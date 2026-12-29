#!/usr/bin/env bash
# tests/secrets-smoke.sh: the secret file rules (SECRET_FILES, docs/GUARDRAILS.md): every launch's --settings carries
# them, merged into the config's own permissions, and doctor says when they are missing. A stub claude records its
# arguments, in a throwaway HOME with made-up files. Needs git and python3. Run: bash tests/secrets-smoke.sh
set -uo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
CCP="$ROOT/bin/cc-parallel"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ccp-secrets.XXXXXX")" && WORK="$(cd -P -- "$WORK" && pwd)" && [ -n "$WORK" ] || { echo "no scratch directory" >&2; exit 1; }
T="${TMPDIR:-/tmp}"; [ "${#T}" -le 50 ] || T=/tmp
TMUX_TMPDIR="$(mktemp -d "${T%/}/ccps.XXXX")" || { echo "no directory for the test's own tmux server" >&2; exit 1; }
export HOME="$WORK/home" TMUX_TMPDIR XDG_CONFIG_HOME="$WORK/home/.config" XDG_STATE_HOME="$WORK/home/.local/state"
mkdir -p "$HOME/Downloads" "$HOME/.ssh" "$WORK/bin"
unset TMUX CC_PARALLEL_CONF
pass=0; fail=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; fail=$((fail + 1)); }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else no "$d"; fi; }
[ -n "${KEEP:-}" ] && trap 'echo "kept $WORK"' EXIT

cat >"$WORK/bin/claude" <<'EOS'
#!/bin/sh
[ "$1" = --version ] && exit 0
while [ $# -gt 0 ]; do [ "$1" = --settings ] && printf '%s' "$2" >"$HOME/settings.json"; shift; done
EOS
chmod +x "$WORK/bin/claude"; export PATH="$WORK/bin:$PATH"
R="$WORK/repo"; git init -q "$R"; git -C "$R" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init
for f in odd_name odd_name.pub config known_hosts; do echo "made up $f" >"$HOME/.ssh/$f"; done
printf '# T1 · a task\n' >"$HOME/Downloads/t1.md"
"$CCP" init --repo "$R" --lanes 1 >/dev/null
CF="$XDG_CONFIG_HOME/cc-parallel/config"; cp "$CF" "$WORK/config"
conf() { { cat "$WORK/config"; printf '%s\n' "$@"; } >"$CF"; }   # init's config plus these lines
launch() { rm -f "$HOME/settings.json"; "$CCP" launch A t1.md >/dev/null 2>&1; [ -s "$HOME/settings.json" ]; }
q() { python3 -I -c 'import json,sys
d = json.load(open(sys.argv[1])); deny = d.get("permissions", {}).get("deny", [])
sys.exit(not eval(sys.argv[2]))' "$HOME/settings.json" "$1"; }

check "init's config names the setting" grep -q '^# SECRET_FILES_EXTRA=' "$CF"
check "a fresh setup's launch passes settings" launch
check "they deny the usual sign-ins" q '{"Read(~/.config/gh/hosts.yml)","Read(~/.claude/.credentials.json)","Read(~/.aws/**)","Read(~/.gnupg/**)"} <= set(deny)'
check "and Parallel's own tokens" q '{"Read(~/.config/cc-parallel*/ntfy*)","Read(~/.config/cc-parallel/dash.token)"} <= set(deny)'
check "a private key is denied whatever its name" q '"Read(~/.ssh/odd_name)" in deny'
check "public keys, config and known_hosts stay open" q 'not any(x in r for r in deny for x in (".pub", ".ssh/config", "known_hosts"))'
check "the hooks are still there" q '"Stop" in d["hooks"]'
"$CCP" doctor >"$WORK/doctor" 2>&1
check "doctor says the rules are on" grep -q '^ok    secret files: [0-9]* rules' "$WORK/doctor"

conf "LAUNCH_SETTINGS_EXTRA='\"enabledPlugins\":{\"x@y\":false},\"autoMode\":{\"hard_deny\":[\"\$defaults\"]},\"permissions\":{\"allow\":[\"Bash(ls *)\"],\"deny\":[\"Bash(git tag *)\",\"Read(~/.netrc)\"]}'"
launch
check "the config's own deny rules are kept beside them" q '"Bash(git tag *)" in deny and "Read(~/.aws/**)" in deny and d["permissions"]["allow"] == ["Bash(ls *)"]'
check "a rule the config already has is not repeated" q 'deny.count("Read(~/.netrc)") == 1'
check "other members are untouched" q 'd["autoMode"]["hard_deny"] == ["$defaults"] and d["enabledPlugins"] == {"x@y": False}'
for p in '{}' '{ "deny": [ ] }' '{"allow":["Bash(ls *)"]}'; do
  conf "LAUNCH_SETTINGS_EXTRA='\"permissions\": $p'"; launch
  check "merges into permissions $p" q '"Read(~/.aws/**)" in deny'
done
conf "LAUNCH_SETTINGS_EXTRA='\"permissions\":{\"deny\":[\"Bash(a *)\"]},\"permissions\":{\"deny\":[\"Bash(b *)\"]}'"
"$CCP" doctor >"$WORK/doctor" 2>&1
check "doctor warns when the config drops the rules (permissions twice)" grep -q '^warn  secret files: [0-9]* of [0-9]* rules do not reach' "$WORK/doctor"

conf "SECRET_FILES_EXTRA=\"~/keys/** /opt/app/token \$HOME/x.key\"" "NTFY_TOKEN_FILE=\"\$HOME/my dir/ntfy.token\""; launch
check "SECRET_FILES_EXTRA adds paths, absolute ones as //path" q '{"Read(~/keys/**)","Read(//opt/app/token)","Read(~/x.key)","Read(~/.aws/**)"} <= set(deny)'
check "NTFY_TOKEN_FILE is covered, wherever it is" q '"Read(~/my dir/ntfy.token)" in deny'
conf 'SECRET_FILES="~/only"'; launch
check "SECRET_FILES replaces the list" q '"Read(~/only)" in deny and "Read(~/.aws/**)" not in deny'

conf 'SECRET_FILES=""'; launch
check "SECRET_FILES empty: no rules" q '"permissions" not in d and "Stop" in d["hooks"]'
"$CCP" doctor >"$WORK/doctor" 2>&1
check "doctor warns that there are none" grep -q '^warn  secret files: no rules' "$WORK/doctor"
conf 'AGENT_A=codex'
"$CCP" doctor >"$WORK/doctor" 2>&1
check "doctor names a lane whose agent does not read them" grep -q "^warn  secret files: the rules are Claude Code's.*: A$" "$WORK/doctor"
check "doctor never prints a key's name or a file's text" bash -c "! grep -q 'odd_name\|made up' '$WORK/doctor'"

echo; echo "secrets-smoke: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
