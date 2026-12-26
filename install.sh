#!/usr/bin/env bash
# ALPM-Panel one-command installer. Keep this filename exactly: install.sh
set -Eeuo pipefail

REPO="https://github.com/cuteboy27/ALPM-.git"
BRANCH="main"
TARGET="${ALPM_INSTALL_DIR:-/opt/ALPM-Panel}"

log() { printf '\n[ALPM] %s\n' "$*"; }
die() { printf '\n[ALPM ERROR] %s\n' "$*" >&2; exit 1; }

[[ "$(id -u)" -eq 0 ]] || die "Run as root: sudo bash install.sh"
command -v git >/dev/null 2>&1 || die "git is required. Install it with: apt-get update && apt-get install -y git"
command -v node >/dev/null 2>&1 || die "Node.js 20+ is required. Install Node.js 20 or newer, then rerun install.sh."
NODE_MAJOR="$(node -p 'Number(process.versions.node.split(".")[0])')"
(( NODE_MAJOR >= 20 )) || die "Node.js 20+ required; found $(node -v)."
command -v npm >/dev/null 2>&1 || die "npm is missing. Install the npm package matching your Node.js version."

# If run from an existing checkout, use it. Otherwise clone into TARGET.
if [[ -f "$PWD/package.json" ]]; then
  PROJECT="$PWD"
elif [[ -f "$PWD/ALPM-Panel/package.json" ]]; then
  PROJECT="$PWD/ALPM-Panel"
elif [[ -d "$TARGET/.git" ]]; then
  PROJECT="$TARGET"
elif [[ -d "$TARGET/ALPM-Panel/.git" ]]; then
  PROJECT="$TARGET/ALPM-Panel"
else
  if [[ -e "$TARGET" ]] && [[ -n "$(find "$TARGET" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then
    die "$TARGET exists but is not a Git checkout. Move/backup it or set ALPM_INSTALL_DIR to an empty directory. Existing files were not changed."
  fi
  mkdir -p "$(dirname "$TARGET")"
  log "Downloading ALPM-Panel from GitHub..."
  git clone --depth 1 --branch "$BRANCH" "$REPO" "$TARGET" || die "GitHub clone failed. Check repository access and branch name."
  if [[ -f "$TARGET/package.json" ]]; then PROJECT="$TARGET"
  elif [[ -f "$TARGET/ALPM-Panel/package.json" ]]; then PROJECT="$TARGET/ALPM-Panel"
  else die "package.json not found after download. Expected it at repository root or in ALPM-Panel/."; fi
fi

if [[ -d "$(dirname "$PROJECT")/.git" ]]; then
  log "Updating existing checkout..."
  git -C "$(dirname "$PROJECT")" pull --ff-only origin "$BRANCH" || die "Git update failed; resolve local changes and rerun."
elif [[ -d "$PROJECT/.git" ]]; then
  log "Updating existing checkout..."
  git -C "$PROJECT" pull --ff-only origin "$BRANCH" || die "Git update failed; resolve local changes and rerun."
fi

[[ -f "$PROJECT/package.json" ]] || die "package.json not found in $PROJECT"
[[ -f "$PROJECT/install.sh" ]] || die "Project install.sh is missing in $PROJECT"
log "Installing dependencies and enabling the 24/7 systemd service..."
cd "$PROJECT"
bash ./install.sh --service
log "Installation finished. Check status with: systemctl status alpm --no-pager"
