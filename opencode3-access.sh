#!/usr/bin/env bash
# opencode3-access.sh — request access to OpenCode V3 (opencode3) and install it.
#
# This single file is what you send to people. It:
#   1. Reads their GitHub username through the GitHub CLI ("gh", must be signed in).
#   2. Sends an access request to the owner as an issue in the public
#      opencode3-access repository.
#   3. Waits while the owner approves or denies it in their dashboard.
#   4. Once approved, downloads the compiled opencode3 binary for the machine and
#      the full source archive, verifies their checksums, and sets up the opencode3
#      command on PATH.
#   5. Later, "opencode3 update" checks the private opencode3-releases repository
#      and installs the newest build and source archive, removing the old ones.
#
# Nothing here contains a server address or personal IP: all traffic goes to
# github.com through the authenticated GitHub CLI.
#
# Usage: bash opencode3-access.sh [options]
set -euo pipefail

OWNER="mobogreatthegreat"
ACCESS_REPO="$OWNER/opencode3-access"
DIST_REPO="$OWNER/opencode3-releases"

if [ -t 1 ]; then
  C_RESET=$'\033[0m'; C_CYAN=$'\033[36m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_RED=$'\033[31m'
else
  C_RESET=""; C_CYAN=""; C_GREEN=""; C_YELLOW=""; C_RED=""
fi
info() { printf '%s==>%s %s\n' "$C_CYAN" "$C_RESET" "$*"; }
ok() { printf '%s%s%s\n' "$C_GREEN" "$*" "$C_RESET"; }
warn() { printf '%swarning:%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
die() { printf '%serror:%s %s\n' "$C_RED" "$C_RESET" "$1" >&2; exit "${2:-1}"; }

usage() {
  cat <<'USAGE'
opencode3-access.sh — request access to OpenCode V3 and install opencode3.

Usage:
  bash opencode3-access.sh [options]

Options:
  --timeout SECONDS   How long to wait for approval (default: 1800)
  --poll SECONDS      How often to check for approval (default: 10)
  --home DIR          Install directory (default: $OPENCODE3_HOME or ~/.local/share/opencode3)
  --bin-dir DIR       Where to put the opencode3 launcher (default: $OPENCODE3_BIN_DIR or ~/.local/bin)
  --no-modify-path    Do not add the launcher directory to your shell configuration
  -h, --help          Show this help

This installer may open a public issue in mobogreatthegreat/opencode3-access with your GitHub
username, platform/architecture, and UTC request time. During setup it also runs the downloaded
opencode3 executable with --version to verify it works.

Requirements: GitHub CLI (https://cli.github.com) signed in with "gh auth login".
USAGE
}

timeout_secs=1800
poll_secs=10
oc3_home_opt=""
bin_dir_opt=""
modify_path=1

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --timeout) [ $# -ge 2 ] || die "--timeout needs a value" 2; timeout_secs=$2; shift 2 ;;
    --timeout=*) timeout_secs=${1#*=}; shift ;;
    --poll) [ $# -ge 2 ] || die "--poll needs a value" 2; poll_secs=$2; shift 2 ;;
    --poll=*) poll_secs=${1#*=}; shift ;;
    --home) [ $# -ge 2 ] || die "--home needs a directory" 2; oc3_home_opt=$2; shift 2 ;;
    --home=*) oc3_home_opt=${1#*=}; shift ;;
    --bin-dir) [ $# -ge 2 ] || die "--bin-dir needs a directory" 2; bin_dir_opt=$2; shift 2 ;;
    --bin-dir=*) bin_dir_opt=${1#*=}; shift ;;
    --no-modify-path) modify_path=0; shift ;;
    *) die "unknown option: $1 (try --help)" 2 ;;
  esac
done

case "$timeout_secs" in ''|*[!0-9]*) die "--timeout must be a number of seconds" 2 ;; esac
case "$poll_secs" in ''|*[!0-9]*) die "--poll must be a number of seconds" 2 ;; esac
[ "$poll_secs" -gt 0 ] || die "--poll must be greater than zero" 2

platform="$(uname -s 2>/dev/null || echo unknown) $(uname -m 2>/dev/null || echo unknown)"
info "If access is not already granted, this opens a public issue in ${ACCESS_REPO} with your GitHub username, platform (${platform}), and UTC request time."
info "During setup the downloaded opencode3 executable is run with --version to verify it works."

OC3_HOME="${oc3_home_opt:-${OPENCODE3_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/opencode3}}"
BIN_DIR="${bin_dir_opt:-${OPENCODE3_BIN_DIR:-$HOME/.local/bin}}"

if ! command -v gh >/dev/null 2>&1; then
  die "GitHub CLI (gh) is required. Install it from https://cli.github.com, then run: gh auth login"
fi
if ! gh auth status >/dev/null 2>&1; then
  die "The GitHub CLI is not signed in. Run: gh auth login"
fi

username=$(gh api user --jq .login 2>/dev/null || true)
[ -n "$username" ] || die "Could not read your GitHub username from gh. Run: gh auth login"
info "Signed in to GitHub as ${username}"

have_access() {
  gh api "repos/$DIST_REPO" >/dev/null 2>&1
}

accept_pending_invitation() {
  local id
  id=$(gh api --paginate /user/repository_invitations --jq ".[] | select(.repository.full_name==\"$DIST_REPO\") | .id" 2>/dev/null | head -n1 || true)
  [ -n "$id" ] || return 1
  gh api -X PATCH "/user/repository_invitations/$id" >/dev/null 2>&1 || return 1
  return 0
}

find_open_issue() {
  gh issue list -R "$ACCESS_REPO" --state open --author "$username" --limit 50 \
    --json number,title \
    --jq ".[] | select(.title == \"Access request: $username\") | .number" 2>/dev/null | head -n1 || true
}

accept_pending_invitation >/dev/null 2>&1 || true

if have_access; then
  ok "Access to opencode3 is already granted."
else
  issue_number=$(find_open_issue)
  if [ -n "$issue_number" ]; then
    info "An open access request already exists (#${issue_number})."
  else
    info "Sending an access request to ${OWNER}..."
    body=$(printf 'GitHub username: %s\nPlatform: %s\nRequested: %s\n\nAutomated access request from the opencode3 installer.\n' \
      "$username" "$platform" "$(date -u '+%Y-%m-%dT%H:%M:%SZ')")
    issue_url=$(gh issue create -R "$ACCESS_REPO" --title "Access request: $username" --body "$body" 2>&1) || die "Could not send the access request: $issue_url" 1
    issue_url=$(printf '%s\n' "$issue_url" | tail -n1)
    issue_number=${issue_url##*/}
    ok "Request sent: ${issue_url}"
  fi

  minutes=$(( (timeout_secs + 59) / 60 ))
  info "Waiting for approval (up to ${minutes} min). Leave this window open."
  deadline=$(( $(date +%s) + timeout_secs ))
  approved=0
  while :; do
    accept_pending_invitation >/dev/null 2>&1 || true
    if have_access; then approved=1; break; fi
    state=$(gh issue view "$issue_number" -R "$ACCESS_REPO" --json state --jq '.state' 2>/dev/null || true)
    if [ "$state" = "CLOSED" ]; then
      accept_pending_invitation >/dev/null 2>&1 || true
      if have_access; then approved=1; break; fi
      die "Your access request was denied or closed by the owner." 3
    fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
      die "Timed out waiting for approval. Run this script again to keep waiting (request #${issue_number} is still open)." 4
    fi
    sleep "$poll_secs"
  done
  [ "$approved" = 1 ] || die "Access request failed." 1
  ok "Access approved."
fi

write_file() {
  local target=$1 mode=$2 tmp
  tmp=$(mktemp "${target}.tmp.XXXXXX") || die "Could not create a temporary file next to ${target}"
  cat > "$tmp"
  chmod "$mode" "$tmp"
  mv -f "$tmp" "$target"
}

path_hint="Add $BIN_DIR to your PATH to run opencode3."
ensure_path() {
  case ":$PATH:" in *":$BIN_DIR:"*) path_hint=""; return 0 ;; esac
  if [ "$modify_path" != 1 ]; then
    warn "$BIN_DIR is not on PATH; add it manually to use opencode3."
    return 0
  fi
  local line updated=0 f
  line="export PATH=\"$BIN_DIR:\$PATH\""
  for f in "$HOME/.bashrc" "$HOME/.zshrc" "$HOME/.profile" "$HOME/.bash_profile"; do
    [ -f "$f" ] || continue
    grep -Fq "# opencode3 bin" "$f" 2>/dev/null && continue
    printf '\n# opencode3 bin\n%s\n' "$line" >> "$f"
    updated=1
  done
  if [ "$updated" = 0 ]; then
    printf '\n# opencode3 bin\n%s\n' "$line" >> "$HOME/.profile"
  fi
  path_hint="${BIN_DIR} was added to your PATH; open a new terminal first if \"opencode3\" is not found."
  info "Added ${BIN_DIR} to PATH in your shell configuration; open a new terminal to use it there."
}

info "Setting up opencode3 in ${OC3_HOME}"
mkdir -p "$OC3_HOME/bin" "$BIN_DIR"

write_file "$OC3_HOME/config" 644 <<OC3_CONFIG_EOF
OWNER="$OWNER"
DIST_REPO="$DIST_REPO"
OC3_CONFIG_EOF

write_file "$OC3_HOME/update.sh" 755 <<'OC3_UPDATE_EOF'
#!/usr/bin/env bash
# opencode3 update — downloads and installs the newest opencode3 build for this machine.
#
# Usage: opencode3 update [--check] [--force] [--tag TAG]
set -euo pipefail

OC3_HOME="${OPENCODE3_HOME:-$(cd "$(dirname "$0")" && pwd)}"
if [ -f "$OC3_HOME/config" ]; then
  # shellcheck disable=SC1091
  . "$OC3_HOME/config"
fi
OWNER="${OWNER:-mobogreatthegreat}"
DIST_REPO="${DIST_REPO:-$OWNER/opencode3-releases}"

if [ -t 1 ]; then
  C_RESET=$'\033[0m'; C_CYAN=$'\033[36m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_RED=$'\033[31m'
else
  C_RESET=""; C_CYAN=""; C_GREEN=""; C_YELLOW=""; C_RED=""
fi
info() { printf '%s==>%s %s\n' "$C_CYAN" "$C_RESET" "$*"; }
ok() { printf '%s%s%s\n' "$C_GREEN" "$*" "$C_RESET"; }
warn() { printf '%swarning:%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
die() { printf '%serror:%s %s\n' "$C_RED" "$C_RESET" "$1" >&2; exit "${2:-1}"; }

print_release_notes() {
  local body
  if ! body=$(gh api "$release_endpoint" --jq .body 2>/dev/null) || [ -z "$body" ]; then
    return 0
  fi
  printf '\n%s────────────────────────────────────────%s\n' "$C_CYAN" "$C_RESET"
  printf '%sWhat'"'"'s new in %s%s\n' "$C_CYAN" "$tag" "$C_RESET"
  printf '%s────────────────────────────────────────%s\n\n' "$C_CYAN" "$C_RESET"
  printf '%s\n\n' "$body"
}

check_only=0
force=0
requested_tag=""

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help)
      cat <<'USAGE'
opencode3 update — download and install the newest opencode3 build.

Usage:
  opencode3 update [options]

Options:
  --check         Only report whether an update is available
  --force         Reinstall even when the installed version matches
  --tag TAG       Install a specific release tag instead of the latest
  -h, --help      Show this help

Requires the GitHub CLI (gh) signed in with "gh auth login".
USAGE
      exit 0
      ;;
    --check) check_only=1; shift ;;
    --force) force=1; shift ;;
    --tag) [ $# -ge 2 ] || die "--tag needs a release tag" 2; requested_tag=$2; shift 2 ;;
    --tag=*) requested_tag=${1#*=}; shift ;;
    *) die "unknown option: $1 (try --help)" 2 ;;
  esac
done

if ! command -v gh >/dev/null 2>&1; then
  die "GitHub CLI (gh) is required to update opencode3. Install it from https://cli.github.com, then run: gh auth login"
fi
if ! gh auth status >/dev/null 2>&1; then
  die "The GitHub CLI is not signed in. Run: gh auth login, then run opencode3 update again."
fi

accept_invitation() {
  local id
  id=$(gh api --paginate /user/repository_invitations --jq ".[] | select(.repository.full_name==\"$DIST_REPO\") | .id" 2>/dev/null | head -n1 || true)
  [ -n "$id" ] || return 1
  gh api -X PATCH "/user/repository_invitations/$id" >/dev/null 2>&1 || return 1
  return 0
}

if [ -n "$requested_tag" ]; then
  release_endpoint="repos/$DIST_REPO/releases/tags/$requested_tag"
else
  release_endpoint="repos/$DIST_REPO/releases/latest"
fi

tag=$(gh api "$release_endpoint" --jq .tag_name 2>/dev/null || true)
if [ -z "$tag" ]; then
  accept_invitation || true
  tag=$(gh api "$release_endpoint" --jq .tag_name 2>/dev/null || true)
fi
[ -n "$tag" ] || die "Could not read the opencode3 release from ${DIST_REPO}. Your access may be pending, denied, or revoked, or gh may not be signed in." 3

installed=""
if [ -f "$OC3_HOME/VERSION" ]; then
  installed=$(head -n1 "$OC3_HOME/VERSION" | tr -d '\r' || true)
fi

if [ "$installed" = "$tag" ] && [ "$force" != 1 ]; then
  ok "opencode3 is up to date (${tag})."
  exit 0
fi

if [ "$check_only" = 1 ]; then
  if [ "$installed" = "$tag" ]; then
    ok "opencode3 is up to date (${tag})."
  else
    info "Update available: ${installed:-not installed} -> ${tag}"
  fi
  exit 0
fi

asset_candidates() {
  local os arch baseline=0 musl=0 v
  os=$(uname -s 2>/dev/null || echo unknown)
  case "$os" in
    Linux) os=linux ;;
    Darwin) os=darwin ;;
    *) return 0 ;;
  esac
  arch=$(uname -m 2>/dev/null || echo unknown)
  case "$arch" in
    x86_64|amd64) arch=x64 ;;
    aarch64|arm64) arch=arm64 ;;
    *) return 0 ;;
  esac
  if [ "$arch" = x64 ]; then
    if [ "$os" = linux ]; then
      if [ -r /proc/cpuinfo ] && ! grep -qw avx2 /proc/cpuinfo 2>/dev/null; then baseline=1; fi
    else
      if [ "$(sysctl -n hw.optional.avx2_0 2>/dev/null || echo 1)" = 0 ]; then baseline=1; fi
    fi
  fi
  if [ "$os" = linux ]; then
    if { command -v ldd >/dev/null 2>&1 && ldd --version 2>&1 | head -n1 | grep -qi musl; } || ls /lib/ld-musl-*.so.1 >/dev/null 2>&1; then
      musl=1
    fi
  fi
  local variants=()
  if [ "$baseline" = 1 ] && [ "$musl" = 1 ]; then
    variants=(-baseline-musl -musl -baseline "")
  elif [ "$baseline" = 1 ]; then
    variants=(-baseline "")
  elif [ "$musl" = 1 ]; then
    variants=(-musl "")
  else
    variants=("")
  fi
  for v in "${variants[@]}"; do
    printf 'opencode3-%s-%s%s\n' "$os" "$arch" "$v"
  done
}

assets=$(gh api "$release_endpoint" --jq '.assets[].name' 2>/dev/null || true)
[ -n "$assets" ] || die "Release ${tag} has no downloadable assets." 5

source_asset="opencode3-source.zip"
source_dir="$OC3_HOME/source"
source_dest="$source_dir/$source_asset"
source_available=0
if printf '%s\n' "$assets" | grep -Fxq "$source_asset"; then
  source_available=1
fi

tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/opencode3-update.XXXXXX")
bin_target="$OC3_HOME/bin/opencode"
bin_backup="$OC3_HOME/bin/.opencode.old.$$"
tmpbin="$OC3_HOME/bin/.opencode.new.$$"
source_tmp="$source_dir/.$source_asset.new.$$"
source_backup="$source_dir/.$source_asset.old.$$"
version_tmp="$OC3_HOME/.VERSION.new.$$"
cleanup() { rm -rf "$tmpdir"; rm -f "$tmpbin" "$source_tmp" "$version_tmp"; }
trap cleanup EXIT
mkdir -p "$OC3_HOME/bin" "$source_dir"
# Remove stale temporary copies from interrupted updates.
rm -f "$OC3_HOME/bin"/.opencode.new.* "$source_dir"/.opencode3-source.zip.new.* "$OC3_HOME"/.VERSION.new.* 2>/dev/null || true

bin_changed=0
source_changed=0
bin_had_old=0
source_had_old=0
fail_install() {
  local msg=$1 restored=1
  if [ "$source_changed" = 1 ]; then
    if [ "$source_had_old" = 1 ] && [ -e "$source_backup" ]; then
      mv -f "$source_backup" "$source_dest" 2>/dev/null || restored=0
    else
      rm -f "$source_dest" 2>/dev/null || restored=0
    fi
    source_changed=0
  fi
  if [ "$bin_changed" = 1 ]; then
    if [ "$bin_had_old" = 1 ] && [ -e "$bin_backup" ]; then
      mv -f "$bin_backup" "$bin_target" 2>/dev/null || restored=0
    else
      rm -f "$bin_target" 2>/dev/null || restored=0
    fi
    bin_changed=0
  fi
  rm -f "$bin_backup" "$source_backup" 2>/dev/null || true
  if [ "$restored" = 1 ]; then
    die "$msg The previous build was kept. Close any running opencode3 processes and run opencode3 update again." 1
  fi
  die "$msg The previous build could not be restored automatically. Close any running opencode3 processes and run opencode3 update again." 1
}

installed_ok=0
seen=""
while IFS= read -r asset; do
  [ -n "$asset" ] || continue
  printf '%s\n' "$assets" | grep -Fxq "$asset" || continue
  seen="${seen} ${asset}"
  info "Downloading ${asset} (${tag})..."
  rm -f "$tmpdir/$asset" "$tmpdir/SHA256SUMS"
  if ! gh release download "$tag" -R "$DIST_REPO" -p "$asset" -p SHA256SUMS -D "$tmpdir" --clobber >/dev/null 2>&1; then
    warn "Could not download ${asset}; trying another build for this machine if one exists."
    continue
  fi
  expected=$(awk -v name="$asset" '{ f=$2; sub(/^\*/, "", f); if (f==name) { print $1; exit } }' "$tmpdir/SHA256SUMS" 2>/dev/null || true)
  if [ -z "$expected" ]; then
    warn "SHA256SUMS has no entry for ${asset}; trying another build if one exists."
    continue
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum "$tmpdir/$asset" | awk '{print $1}')
  elif command -v shasum >/dev/null 2>&1; then
    actual=$(shasum -a 256 "$tmpdir/$asset" | awk '{print $1}')
  else
    die "Neither sha256sum nor shasum is available to verify the download." 1
  fi
  if [ "$actual" != "$expected" ]; then
    die "Checksum mismatch for ${asset} (expected ${expected}, got ${actual})." 1
  fi
  cp "$tmpdir/$asset" "$tmpbin" || die "Could not stage ${asset} in $OC3_HOME/bin." 1
  chmod 755 "$tmpbin" || die "Could not make ${asset} executable." 1
  if ! "$tmpbin" --version >/dev/null 2>&1; then
    rm -f "$tmpbin"
    warn "${asset} does not run on this machine; trying another build if one exists."
    continue
  fi

  if [ "$source_available" = 1 ]; then
    info "Downloading ${source_asset} (${tag})..."
    rm -f "$tmpdir/$source_asset"
    if ! gh release download "$tag" -R "$DIST_REPO" -p "$source_asset" -D "$tmpdir" --clobber >/dev/null 2>&1; then
      die "Could not download ${source_asset} from release ${tag}." 5
    fi
    source_expected=$(awk -v name="$source_asset" '{ f=$2; sub(/^\*/, "", f); if (f==name) { print $1; exit } }' "$tmpdir/SHA256SUMS" 2>/dev/null || true)
    if [ -z "$source_expected" ]; then
      die "SHA256SUMS has no entry for ${source_asset} in release ${tag}." 1
    fi
    if command -v sha256sum >/dev/null 2>&1; then
      source_actual=$(sha256sum "$tmpdir/$source_asset" | awk '{print $1}')
    elif command -v shasum >/dev/null 2>&1; then
      source_actual=$(shasum -a 256 "$tmpdir/$source_asset" | awk '{print $1}')
    else
      die "Neither sha256sum nor shasum is available to verify the download." 1
    fi
    if [ "$source_actual" != "$source_expected" ]; then
      die "Checksum mismatch for ${source_asset} (expected ${source_expected}, got ${source_actual})." 1
    fi
    cp "$tmpdir/$source_asset" "$source_tmp" || die "Could not stage ${source_asset} in $source_dir." 1
  else
    warn "Release ${tag} does not include ${source_asset}; no source archive will be installed."
  fi

  printf '%s\n' "$tag" > "$version_tmp" || die "Could not write the new opencode3 version." 1

  bin_changed=0
  source_changed=0
  bin_had_old=0
  source_had_old=0
  if [ -e "$bin_target" ]; then
    if ! ln "$bin_target" "$bin_backup" 2>/dev/null; then
      cp -p "$bin_target" "$bin_backup" || die "Could not back up the existing opencode executable." 1
    fi
    bin_had_old=1
  fi
  if [ -e "$source_dest" ]; then
    if ! ln "$source_dest" "$source_backup" 2>/dev/null; then
      cp -p "$source_dest" "$source_backup" || die "Could not back up ${source_asset}." 1
    fi
    source_had_old=1
  fi

  if [ "$source_available" = 1 ]; then
    mv -f "$source_tmp" "$source_dest" || fail_install "Could not install ${source_asset} in $source_dir."
    source_changed=1
  fi
  mv -f "$tmpbin" "$bin_target" || fail_install "Could not replace opencode in $OC3_HOME/bin."
  bin_changed=1
  # VERSION records a completed install, so write it last.
  mv -f "$version_tmp" "$OC3_HOME/VERSION" || fail_install "Could not update $OC3_HOME/VERSION."

  bin_changed=0
  source_changed=0
  bin_had_old=0
  source_had_old=0
  rm -f "$bin_backup" "$source_backup" 2>/dev/null || true
  if [ "$source_available" != 1 ]; then
    rm -f "$source_dest" 2>/dev/null || true
  fi
  for stale in "$source_dir"/*.zip; do
    [ -e "$stale" ] || continue
    [ "$stale" = "$source_dest" ] && continue
    rm -f "$stale" 2>/dev/null || true
  done
  installed_ok=1
  break
done < <(asset_candidates)

if [ "$installed_ok" != 1 ]; then
  die "No usable opencode3 build was found for this machine in release ${tag}. Tried:${seen:- none}. Ask the owner to publish an asset for your OS and architecture." 5
fi

if [ -n "$installed" ] && [ "$installed" != "$tag" ]; then
  ok "opencode3 updated: ${installed} -> ${tag}"
else
  ok "opencode3 installed: ${tag}"
fi
print_release_notes
OC3_UPDATE_EOF

info "Downloading the latest opencode3 build..."
bash "$OC3_HOME/update.sh" --force || die "opencode3 download or installation failed." 1

wrapper="$BIN_DIR/opencode3"
if [ -e "$wrapper" ] && ! grep -Fq 'opencode3 launcher' "$wrapper" 2>/dev/null; then
  cp -p "$wrapper" "$wrapper.backup"
  warn "Backed up the existing ${wrapper} to ${wrapper}.backup"
fi

write_file "$wrapper" 755 <<OC3_WRAPPER_EOF
#!/bin/sh
# opencode3 launcher (managed by the opencode3-access installer)
OC3_HOME="$OC3_HOME"
export OPENCODE_DISABLE_CHANNEL_DB=1
export OPENCODE_DISABLE_AUTOUPDATE=1
case "\${1:-}" in
  update|upgrade)
    shift
    exec "\$OC3_HOME/update.sh" "\$@"
    ;;
esac
exec "\$OC3_HOME/bin/opencode" "\$@"
OC3_WRAPPER_EOF

ensure_path

version_out=$("$OC3_HOME/bin/opencode" --version 2>/dev/null | head -n1 || true)
if [ -n "$version_out" ]; then
  ok "Installed ${version_out}"
fi

cat <<EOF

OpenCode V3 is ready.

  Start it:   opencode3
  Update it:  opencode3 update
  Check only: opencode3 update --check

${path_hint}
EOF