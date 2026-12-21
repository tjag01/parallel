#!/usr/bin/env bash
# tests/pin-installer.sh [VERSION]: point install.sh at release VERSION (default: bin/cc-parallel's own VERSION).
# It writes PIN_VERSION and PIN_SHA256, the SHA-256 of bin/cc-parallel as tag vVERSION holds it (or as the working tree
# holds it, while that tag does not exist yet and the working tree's VERSION is VERSION). Run it when a release is cut,
# and again if a release number changes before its tag is made. tests/install-smoke.sh checks the pin.
set -euo pipefail
ROOT="$(cd -P "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
own="$(sed -n 's/^VERSION="\([^"]*\)".*/\1/p' bin/cc-parallel | head -n 1)"
v="${1:-$own}"; v="${v#v}"
sum() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi; }
if git rev-parse -q --verify "refs/tags/v$v" >/dev/null; then s="$(git show "v$v:bin/cc-parallel" | sum)"; from="tag v$v"
elif [ "$v" = "$own" ]; then s="$(sum <bin/cc-parallel)"; from="the working tree (no tag v$v yet: make it at the commit holding this file)"
else echo "pin-installer: no tag v$v here, and bin/cc-parallel is $own (git fetch --tags?)" >&2; exit 1; fi
sed -e "s/^PIN_VERSION=\"[^\"]*\"/PIN_VERSION=\"$v\"/" -e "s/^PIN_SHA256=\"[^\"]*\"/PIN_SHA256=\"$s\"/" install.sh >install.sh.new
chmod 755 install.sh.new; mv -f install.sh.new install.sh
echo "install.sh now installs v$v, SHA-256 $s, from $from"
