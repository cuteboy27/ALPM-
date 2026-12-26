#!/usr/bin/env bash
# ALPM Panel one-command installer. Keep this filename exactly: install.sh
set -Eeuo pipefail

REPO="https://github.com/cuteboy27/ALPM-.git"
BRANCH="main"
TARGET="${ALPM_INSTALL_DIR:-/opt/ALPM-Panel}"
SERVICE="alpm"

log(){ printf '\n[ALPM] %s\n' "$*"; }
die(){ printf '\n[ALPM ERROR] %s\n' "$*" >&2; exit 1; }

[[ "$(id -u)" -eq 0 ]] || die "Root required. Run: sudo bash install.sh"
command -v apt-get >/dev/null 2>&1 || die "This installer currently supports Debian/Ubuntu (apt-get)."

export DEBIAN_FRONTEND=noninteractive
log "Installing system dependencies..."
apt-get update -y
apt-get install -y ca-certificates curl git openssl build-essential python3 make g++

# NodeSource's nodejs package includes npm; do not install the conflicting 'npm' apt package separately.
if ! command -v node >/dev/null 2>&1 || [[ "$(node -p 'Number(process.versions.node.split(".")[0])' 2>/dev/null || echo 0)" -lt 20 ]]; then
  log "Installing Node.js 22 (includes npm)..."
  curl -fsSL https://deb.nodesource.com/setup_22.x -o /tmp/alpm-nodesource-setup.sh
  bash /tmp/alpm-nodesource-setup.sh
  apt-get install -y nodejs
fi
command -v node >/dev/null 2>&1 || die "Node.js installation failed."
command -v npm >/dev/null 2>&1 || die "npm was not installed with Node.js."
NODE_MAJOR="$(node -p 'Number(process.versions.node.split(".")[0])')"
(( NODE_MAJOR >= 20 )) || die "Node.js 20+ required; found $(node -v)."

if [[ -f "$PWD/package.json" ]]; then
  PROJECT="$PWD"
elif [[ -f "$PWD/ALPM-Panel/package.json" ]]; then
  PROJECT="$PWD/ALPM-Panel"
elif [[ -f "$TARGET/package.json" ]]; then
  PROJECT="$TARGET"
else
  if [[ -e "$TARGET" ]] && [[ -n "$(find "$TARGET" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then
    die "$TARGET already exists and is not an ALPM Panel install. Back it up or set ALPM_INSTALL_DIR to another empty path."
  fi
  mkdir -p "$(dirname "$TARGET")"
  log "Downloading panel source from GitHub..."
  git clone --depth 1 --branch "$BRANCH" "$REPO" "$TARGET" || die "Could not clone GitHub repository. Confirm that the repository is public and branch '$BRANCH' exists."
  if [[ -f "$TARGET/package.json" ]]; then PROJECT="$TARGET"
  elif [[ -f "$TARGET/ALPM-Panel/package.json" ]]; then PROJECT="$TARGET/ALPM-Panel"
  else die "package.json not found. Expected repository root/package.json or ALPM-Panel/package.json."; fi
fi

[[ -f "$PROJECT/package.json" ]] || die "package.json not found in $PROJECT"
[[ -f "$PROJECT/app.js" ]] || die "app.js not found in $PROJECT"
cd "$PROJECT"

log "Installing panel dependencies..."
if [[ ! -f .env ]]; then
  [[ -f .env.example ]] || die ".env.example is missing."
  sed -e "s|^SESSION_SECRET=.*|SESSION_SECRET=$(openssl rand -hex 32)|" \
      -e "s|^ENCRYPTION_KEY=.*|ENCRYPTION_KEY=$(openssl rand -hex 32)|" \
      -e 's|^COOKIE_SECURE=.*|COOKIE_SECURE=auto|' .env.example > .env
  chmod 600 .env
  log "Created secure .env file. Existing .env files are preserved."
fi
npm install --omit=dev

PORT="$(node -e 'require("dotenv").config({path:".env"}); let p=Number(process.env.PORT||3000); console.log(Number.isInteger(p)&&p>0&&p<65536?p:3000)')"

log "Creating and starting 24/7 systemd service..."
cat > "/etc/systemd/system/${SERVICE}.service" <<UNIT
[Unit]
Description=ALPM Panel
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${PROJECT}
Environment=NODE_ENV=production
ExecStart=$(command -v node) ${PROJECT}/app.js
Restart=always
RestartSec=5
User=root

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now "$SERVICE"
sleep 2
systemctl is-active --quiet "$SERVICE" || { systemctl status "$SERVICE" --no-pager || true; die "Panel service did not start. Check: journalctl -u ${SERVICE} -n 100 --no-pager"; }

# Open the configured port when UFW is installed and active.
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then
  ufw allow "${PORT}/tcp" >/dev/null || log "Could not add UFW rule automatically; allow TCP port ${PORT} manually."
fi

PUBLIC_IP="$(curl -4fsS --max-time 8 https://api.ipify.org 2>/dev/null || true)"
if [[ -z "$PUBLIC_IP" ]]; then
  PUBLIC_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
fi
[[ -n "$PUBLIC_IP" ]] || PUBLIC_IP="YOUR_SERVER_IP"

printf '\n============================================================\n'
printf '  ALPM PANEL INSTALLED AND RUNNING\n'
printf '============================================================\n'
printf '  Browser URL : http://%s:%s\n' "$PUBLIC_IP" "$PORT"
printf '  Install dir : %s\n' "$PROJECT"
printf '  Service     : systemctl status %s\n' "$SERVICE"
printf '  Logs        : journalctl -u %s -f\n' "$SERVICE"
printf '============================================================\n'
printf 'Copy this URL and open it in your browser.\n'
printf 'If it does not open, allow TCP port %s in your VPS/cloud firewall.\n\n' "$PORT"
