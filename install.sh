#!/usr/bin/env bash
# ALPM VPS Control Panel installer
# Usage: sudo bash install.sh
set -Eeuo pipefail

APP_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SERVICE_NAME="alpm"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"

log() { printf '\n[ALPM] %s\n' "$*"; }
fail() { printf '\n[ALPM ERROR] %s\n' "$*" >&2; exit 1; }

[[ "$(id -u)" -eq 0 ]] || fail "Run as root: sudo bash install.sh"
cd "$APP_DIR"

[[ -f package.json ]] || fail "package.json not found. Put install.sh in the ALPM-Panel project root."
[[ -f app.js ]] || fail "app.js not found. Put install.sh in the ALPM-Panel project root."

command -v apt-get >/dev/null 2>&1 || fail "This installer currently supports Ubuntu/Debian (apt)."

log "Installing system dependencies..."
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y ca-certificates curl openssl python3 make g++ build-essential

if ! command -v node >/dev/null 2>&1 || [[ "$(node -p 'Number(process.versions.node.split(".")[0])' 2>/dev/null || echo 0)" -lt 20 ]]; then
  log "Installing Node.js 22..."
  install -d -m 0755 /etc/apt/keyrings
  curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
    | gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg
  chmod 644 /etc/apt/keyrings/nodesource.gpg
  echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_22.x nodistro main" \
    > /etc/apt/sources.list.d/nodesource.list
  apt-get update
  apt-get install -y nodejs
fi

command -v npm >/dev/null 2>&1 || fail "npm is missing from the Node.js installation."
log "Using Node $(node -v) and npm $(npm -v)"

if [[ ! -f .env ]]; then
  [[ -f .env.example ]] || fail ".env.example is missing."
  sed \
    -e "s|^SESSION_SECRET=.*|SESSION_SECRET=$(openssl rand -hex 32)|" \
    -e "s|^ENCRYPTION_KEY=.*|ENCRYPTION_KEY=$(openssl rand -hex 32)|" \
    -e "s|^COOKIE_SECURE=.*|COOKIE_SECURE=auto|" \
    .env.example > .env
  chmod 600 .env
  log "Created .env with fresh secrets."
else
  log "Existing .env preserved."
fi

log "Installing application dependencies..."
npm install --omit=dev

log "Creating systemd service..."
cat > "$SERVICE_FILE" <<UNIT
[Unit]
Description=ALPM VPS Control Panel
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=$APP_DIR
ExecStart=$(command -v node) $APP_DIR/app.js
Restart=on-failure
RestartSec=5
Environment=NODE_ENV=production

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable "$SERVICE_NAME"
systemctl restart "$SERVICE_NAME"

log "Installation finished."
systemctl --no-pager --full status "$SERVICE_NAME" || true
SERVER_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
printf '\nOpen the panel at: http://%s:3000\n' "${SERVER_IP:-YOUR_SERVER_IP}"
printf 'Logs: journalctl -u %s -f\n' "$SERVICE_NAME"
printf 'IMPORTANT: Back up %s/.env and %s/data/ securely.\n' "$APP_DIR" "$APP_DIR"
