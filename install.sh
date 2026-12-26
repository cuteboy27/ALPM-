#!/usr/bin/env bash
# LPM Panel installer v2026.12.27.2 — keep filename exactly: install.sh
set -Eeuo pipefail

SERVICE="alpm"
TARGET="${ALPM_INSTALL_DIR:-/opt/ALPM-Panel}"

need_root(){
  if [[ "$(id -u)" -ne 0 ]]; then echo "Run as root: sudo bash install.sh" >&2; exit 1; fi
}

install_panel(){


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
apt-get install -y ca-certificates curl git openssl build-essential python3 make g++ unzip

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

find_project() {
  local base="$1" found=""
  # Search common layouts first, then nested folders (but never node_modules).
  for candidate in "$base" "$base/ALPM-Panel" "$base/LPM-Panel" "$base/panel" "$base/app"; do
    if [[ -f "$candidate/package.json" && -f "$candidate/app.js" ]]; then
      printf '%s' "$candidate"; return 0
    fi
  done
  found="$(find "$base" -maxdepth 6 -type d \( -name node_modules -o -name .git \) -prune -o -type f -name package.json -print 2>/dev/null | while IFS= read -r pkg; do d="$(dirname "$pkg")"; [[ -f "$d/app.js" ]] && { printf '%s\n' "$d"; break; }; done)"
  [[ -n "$found" ]] && { printf '%s' "$found"; return 0; }
  return 1
}

PROJECT=""
if [[ -f "$PWD/package.json" && -f "$PWD/app.js" ]]; then
  PROJECT="$PWD"
elif [[ -d "$TARGET" ]]; then
  PROJECT="$(find_project "$TARGET" || true)"
fi

if [[ -z "$PROJECT" ]]; then
  # Never fail just because a previous failed attempt left /opt/ALPM-Panel behind.
  # Preserve the directory under a timestamped backup; do not delete user data.
  if [[ -e "$TARGET" ]]; then
    BACKUP="${TARGET}.backup.$(date +%Y%m%d%H%M%S)"
    [[ ! -e "$BACKUP" ]] || BACKUP="${BACKUP}.$$"
    mv -- "$TARGET" "$BACKUP" || die "Cannot move existing directory $TARGET to backup $BACKUP. Check permissions and disk space."
    log "Existing folder was not a valid panel source; safely backed it up to: $BACKUP"
  fi
  mkdir -p "$(dirname "$TARGET")"
  log "Downloading panel source from GitHub..."
  git clone --depth 1 --branch "$BRANCH" "$REPO" "$TARGET" || die "Could not clone GitHub repository. Confirm that the repository is public and branch '$BRANCH' exists."
  PROJECT="$(find_project "$TARGET" || true)"
fi

# Some repositories publish the application as a ZIP instead of loose source files.
if [[ -z "$PROJECT" ]]; then
  ZIP_FILE="$(find "$TARGET" -maxdepth 6 -type f \( -iname '*.zip' -o -iname '*.ZIP' \) -not -path '*/.git/*' -print -quit 2>/dev/null || true)"
  if [[ -n "$ZIP_FILE" ]]; then
    EXTRACT_DIR="$TARGET/.installer-extracted"
    mkdir -p "$EXTRACT_DIR"
    unzip -oq "$ZIP_FILE" -d "$EXTRACT_DIR" || die "Could not extract source archive: $ZIP_FILE"
    PROJECT="$(find_project "$EXTRACT_DIR" || true)"
  fi
fi

[[ -n "$PROJECT" ]] || {
  echo "[ALPM] Files found in downloaded repository:" >&2
  find "$TARGET" -maxdepth 3 -type f -printf '  %P\n' 2>/dev/null | head -80 >&2 || true
  die "Panel source not found. The GitHub main branch must contain package.json and app.js (or a ZIP containing them). Upload the complete LPM Panel source to the repository, then rerun install.sh."
}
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

}

uninstall_panel(){
  need_root
  systemctl stop "$SERVICE" 2>/dev/null || true
  systemctl disable "$SERVICE" 2>/dev/null || true
  rm -f "/etc/systemd/system/${SERVICE}.service"
  systemctl daemon-reload
  echo "Service removed. Panel files and database are preserved at: $TARGET"
}

restart_panel(){ need_root; systemctl restart "$SERVICE"; systemctl --no-pager --full status "$SERVICE" || true; }
stop_panel(){ need_root; systemctl stop "$SERVICE"; echo "LPM Panel stopped."; }

delete_panel(){
  need_root
  echo "WARNING: This permanently deletes $TARGET, including panel files and local database/uploads."
  read -r -p "Type DELETE to confirm: " answer
  [[ "$answer" == "DELETE" ]] || { echo "Cancelled."; return; }
  systemctl stop "$SERVICE" 2>/dev/null || true
  systemctl disable "$SERVICE" 2>/dev/null || true
  rm -f "/etc/systemd/system/${SERVICE}.service"
  systemctl daemon-reload
  rm -rf -- "$TARGET"
  echo "LPM Panel files deleted."
}

menu(){
  need_root
  # Install the full-screen menu helper on Debian/Ubuntu when available.
  if ! command -v whiptail >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y >/dev/null 2>&1 || true
    apt-get install -y whiptail >/dev/null 2>&1 || true
  fi
  while true; do
    choice=""
    if command -v whiptail >/dev/null 2>&1; then
      choice=$(whiptail --title "LPM PANEL CONTROL CENTER" --menu "Select an action" 20 72 8 \
        INSTALL "Install / Update LPM Panel" \
        UNINSTALL "Uninstall service (keep files)" \
        RESTART "Restart panel" \
        STOP "Stop panel" \
        DELETE "Delete panel and all local data" \
        EXIT "Exit" 3>&1 1>&2 2>&3) || choice=EXIT
    else
      echo
      echo "=============================================================="
      echo "                    LPM PANEL CONTROL CENTER"
      echo "=============================================================="
      echo "  1) Install / Update LPM Panel"
      echo "  2) Uninstall service (keep files)"
      echo "  3) Restart panel"
      echo "  4) Stop panel"
      echo "  5) Delete panel and all local data"
      echo "  0) Exit"
      read -r -p "Choose: " n
      case "$n" in 1) choice=INSTALL;; 2) choice=UNINSTALL;; 3) choice=RESTART;; 4) choice=STOP;; 5) choice=DELETE;; *) choice=EXIT;; esac
    fi
    case "$choice" in
      INSTALL) install_panel ;;
      UNINSTALL) uninstall_panel ;;
      RESTART) restart_panel ;;
      STOP) stop_panel ;;
      DELETE) delete_panel ;;
      *) clear 2>/dev/null || true; exit 0 ;;
    esac
    if command -v whiptail >/dev/null 2>&1; then whiptail --msgbox "Action finished." 8 42 || true; else read -r -p "Press Enter to return to menu..." _; fi
  done
}

menu
