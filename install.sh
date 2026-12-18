#!/bin/sh
# Parallel installer: puts cc-parallel in ~/.local/bin, from a pinned release, after checking its SHA-256.
#
#   curl -fsSL https://raw.githubusercontent.com/tjag01/parallel/main/install.sh | sh
#   curl -fsSL https://raw.githubusercontent.com/tjag01/parallel/main/install.sh | sh -s -- --no-init
#
# No sudo: everything goes under your home (PREFIX, default ~/.local). It changes no shell start-up file; if
# ~/.local/bin is not on your PATH it prints the line to add. Then, in a terminal, it runs `cc-parallel init`, which
# checks tmux, git and Claude Code, asks for your repo, the lanes and the model floor, and can start a demo task.
#
# Options (or the environment variable beside each):
#   --version X      install release vX instead of the pinned one (PARALLEL_VERSION); needs --sha256
#   --sha256 HEX     the SHA-256 that release's bin/cc-parallel must have (PARALLEL_SHA256)
#   --prefix DIR     install under DIR/bin and DIR/share/cc-parallel (PARALLEL_PREFIX, default ~/.local)
#   --no-init        do not run cc-parallel init afterwards (PARALLEL_NO_INIT=1)
#   --force          replace a cc-parallel in DIR/bin that this installer did not put there
#   --uninstall      remove what this installer put there (your config and lanes are left alone)
#
# Runs on Linux, macOS and Windows inside WSL2. MIT licence. https://github.com/tjag01/parallel
set -eu

# The release this installer installs, and the SHA-256 of that release's bin/cc-parallel. tests/pin-installer.sh
# rewrites these two lines when a release is cut; tests/install-smoke.sh checks them.
PIN_VERSION="0.2.44"
PIN_SHA256="efcf29dfe79310d7df6f338efa0669847b4811feae591cbc05bea84b46c6472f"

BASE_URL="${PARALLEL_BASE_URL:-https://raw.githubusercontent.com/tjag01/parallel}"
version="${PARALLEL_VERSION:-}"
want="${PARALLEL_SHA256:-}"
prefix="${PARALLEL_PREFIX:-${HOME:?HOME is not set}/.local}"
no_init="${PARALLEL_NO_INIT:-}"
force=""
uninstall=""

say() { printf '%s\n' "$*"; }
warn() { printf 'install: %s\n' "$*" >&2; }
die() { printf 'install: %s\n' "$*" >&2; exit 1; }
usage() {
  cat <<EOF
Parallel installer (installs release v$PIN_VERSION of cc-parallel into ~/.local/bin, no sudo)
  curl -fsSL https://raw.githubusercontent.com/tjag01/parallel/main/install.sh | sh -s -- [options]
  --version X      another release (needs --sha256)     --sha256 HEX   that release's bin/cc-parallel SHA-256
  --prefix DIR     install under DIR (default ~/.local)  --no-init      do not run cc-parallel init afterwards
  --force          replace a cc-parallel not put there by this installer
  --uninstall      remove what this installer put there (config and lanes stay)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --version) [ $# -ge 2 ] || die "--version needs a value"; version="${2#v}"; shift 2 ;;
    --sha256) [ $# -ge 2 ] || die "--sha256 needs a value"; want="$2"; shift 2 ;;
    --prefix) [ $# -ge 2 ] || die "--prefix needs a value"; prefix="$2"; shift 2 ;;
    --no-init) no_init=1; shift ;;
    --force) force=1; shift ;;
    --uninstall) uninstall=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option $1 (--help lists them)" ;;
  esac
done

case "$(uname -s 2>/dev/null)" in
  MINGW*|MSYS*|CYGWIN*) die "on Windows, run this inside WSL2 (Parallel needs tmux): https://learn.microsoft.com/windows/wsl/install" ;;
esac
[ "$(id -u 2>/dev/null || echo 1)" = 0 ] && warn "you are root; no sudo is needed, and this installs into root's home ($HOME)"

bindir="$prefix/bin"
share="$prefix/share/cc-parallel"
link="$bindir/cc-parallel"

ours() { # is $link a link into $share (or absent)?
  [ -e "$link" ] || [ -L "$link" ] || return 0
  [ -L "$link" ] || return 1
  case "$(readlink "$link")" in "$share"/*) return 0 ;; *) return 1 ;; esac
}

if [ -n "$uninstall" ]; then
  ours || die "$link was not put there by this installer; left alone"
  rm -f "$link"; rm -rf "$share"
  say "removed $link and $share (your config in ~/.config/cc-parallel and your lanes are untouched)"
  exit 0
fi

if [ -z "$version" ] || [ "$version" = "$PIN_VERSION" ]; then
  version="$PIN_VERSION"; [ -n "$want" ] || want="$PIN_SHA256"
fi
case "$version" in *[!0-9.]*|'') die "--version takes a release number such as $PIN_VERSION" ;; esac
[ -n "$want" ] || die "v$version is not the pinned release (v$PIN_VERSION): give its SHA-256 with --sha256, or leave --version out"
want="$(printf '%s' "$want" | tr 'A-F' 'a-f')"
case "$want" in *[!0-9a-f]*) die "--sha256 takes 64 hex digits" ;; esac
[ "${#want}" -eq 64 ] || die "--sha256 takes 64 hex digits"

if command -v curl >/dev/null 2>&1; then fetch() { curl -fsSL --retry 3 -o "$2" "$1"; }
elif command -v wget >/dev/null 2>&1; then fetch() { wget -q -O "$2" "$1"; }
else die "needs curl or wget"; fi
if command -v sha256sum >/dev/null 2>&1; then sum() { sha256sum "$1" | cut -d' ' -f1; }
elif command -v shasum >/dev/null 2>&1; then sum() { shasum -a 256 "$1" | cut -d' ' -f1; }
elif command -v openssl >/dev/null 2>&1; then sum() { openssl dgst -sha256 -r "$1" | cut -d' ' -f1; }
else die "needs sha256sum, shasum or openssl to check the download"; fi

ours || [ -n "$force" ] || die "$link already exists and is not from this installer (a git checkout's link?).
  To keep using that one, you are done. To replace it with release v$version, run again with --force."

tmp="$(mktemp -d "${TMPDIR:-/tmp}/cc-parallel-install.XXXXXX")" || die "could not make a temporary directory"
trap 'rm -rf "$tmp"' EXIT INT TERM
url="$BASE_URL/v$version/bin/cc-parallel"
say "Parallel v$version: downloading $url"
fetch "$url" "$tmp/cc-parallel" || die "download failed: $url"
got="$(sum "$tmp/cc-parallel")"
if [ "$got" != "$want" ]; then
  die "checksum mismatch, nothing installed.
  expected $want
  got      $got"
fi
say "checksum ok ($got)"

mkdir -p "$share/$version" "$bindir"
cp "$tmp/cc-parallel" "$share/$version/cc-parallel.new"
chmod 755 "$share/$version/cc-parallel.new"
mv -f "$share/$version/cc-parallel.new" "$share/$version/cc-parallel"
rm -f "$link.new"; ln -s "$share/$version/cc-parallel" "$link.new" && mv -f "$link.new" "$link"
for d in "$share"/*; do   # older versions this installer put there
  [ -d "$d" ] && [ "$d" != "$share/$version" ] && rm -rf "$d"
done
say "installed $link -> $share/$version/cc-parallel"

# What Parallel needs, and how to get it here.
os="$(uname -s 2>/dev/null || echo unknown)"
hint() {
  if [ "$os" = Darwin ]; then
    if command -v brew >/dev/null 2>&1; then echo "brew install $1"; else echo "install Homebrew (https://brew.sh), then: brew install $1"; fi
  elif command -v apt-get >/dev/null 2>&1; then echo "sudo apt-get install -y $1"
  elif command -v dnf >/dev/null 2>&1; then echo "sudo dnf install -y $1"
  elif command -v pacman >/dev/null 2>&1; then echo "sudo pacman -S $1"
  elif command -v zypper >/dev/null 2>&1; then echo "sudo zypper install $1"
  elif command -v apk >/dev/null 2>&1; then echo "sudo apk add $1"
  else echo "install $1 with your package manager"; fi
}
missing=""
bash4=""
for b in bash /opt/homebrew/bin/bash /usr/local/bin/bash /home/linuxbrew/.linuxbrew/bin/bash; do
  command -v "$b" >/dev/null 2>&1 || continue
  v="$("$b" -c 'echo "${BASH_VERSINFO[0]}"' 2>/dev/null || echo 0)"
  [ "${v:-0}" -ge 4 ] 2>/dev/null && { bash4=1; break; }
done
[ -n "$bash4" ] || { say "  needs bash 4 or newer: $(hint bash)"; missing=1; }
command -v git >/dev/null 2>&1 || { say "  needs git: $(hint git)"; missing=1; }
command -v tmux >/dev/null 2>&1 || { say "  needs tmux: $(hint tmux)"; missing=1; }
command -v claude >/dev/null 2>&1 || say "  needs Claude Code: curl -fsSL https://claude.ai/install.sh | bash   (https://code.claude.com/docs/en/setup)"

onpath=""
case ":${PATH:-}:" in *":$bindir:"*) onpath=1 ;; esac
if [ -z "$onpath" ]; then
  rc="$HOME/.profile"; case "${SHELL:-}" in */zsh) rc="$HOME/.zshrc" ;; */bash) rc="$HOME/.bashrc" ;; esac
  say ""
  say "$bindir is not on your PATH. Add it, then open a new terminal:"
  say "  echo 'export PATH=\"$bindir:\$PATH\"' >> $rc"
fi

if [ -n "$no_init" ] || [ -n "$missing" ] || [ ! -t 1 ] || ! (exec </dev/tty) 2>/dev/null; then   # init asks: a person must be there
  say ""
  [ -n "$missing" ] && say "Install what is missing above, then set up your first repo:"
  say "next: cc-parallel init      (it asks a few questions and can start a demo task)"
  exit 0
fi
say ""
say "Setting up: cc-parallel init (Ctrl-C to do it later)"
say ""
"$link" init --wizard </dev/tty
