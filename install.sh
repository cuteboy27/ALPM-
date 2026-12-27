#!/usr/bin/env bash
# ALPM Panel installer and updater for CentOS Stream / AlmaLinux / Rocky / RHEL 8+, Debian and Ubuntu.
#
#   curl -fsSL https://raw.githubusercontent.com/cuteboy27/ALPM-/main/install.sh | sudo bash
#
# From an extracted ALPM-Panel folder, without GitHub:  sudo bash install.sh local
#
# Run it again at any time to update: .env, the database and uploads are kept.
# After installing, "sudo alpm" opens a menu. Direct use: alpm update|restart|stop|status|uninstall|delete
set -Eeuo pipefail

ZIP_URL="${ALPM_ZIP_URL:-https://github.com/cuteboy27/ALPM-/raw/main/ALPM-Panel.zip}"
TARGET="${ALPM_INSTALL_DIR:-/opt/ALPM-Panel}"
SERVICE="alpm"
UNIT="/etc/systemd/system/$SERVICE.service"
STAGE=""
LOCAL_SRC=""

log() { printf '\n[ALPM] %s\n' "$*"; }
die() { printf '\n[ALPM ERROR] %s\n' "$*" >&2; exit 1; }
cleanup() { if [ -n "$STAGE" ]; then rm -rf -- "$STAGE"; fi; }
trap cleanup EXIT

check_system() {
  [ "$(id -u)" -eq 0 ] || die "Run as root (use sudo)."
  case "$TARGET" in /*/*) ;; *) die "Install folder must be a full path such as /opt/ALPM-Panel." ;; esac
  command -v systemctl >/dev/null || die "This server does not use systemd."
}

node_major() { node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0; }

install_packages() {
  if command -v apt-get >/dev/null; then install_packages_apt
  elif command -v dnf >/dev/null; then install_packages_dnf
  else die "This system is not supported. Use CentOS Stream/AlmaLinux/Rocky 8 or newer, Debian or Ubuntu."
  fi
  [ "$(node_major)" -ge 20 ] || die "Node.js 20 or newer could not be installed."
  command -v npm >/dev/null || die "npm is missing."
}

install_packages_dnf() {
  log "Installing system packages (dnf)..."
  # curl is left alone: minimal images ship curl-minimal, which conflicts with it.
  dnf install -y ca-certificates openssl unzip tar findutils gcc-c++ make python3
  if [ "$(node_major)" -lt 20 ] || ! command -v npm >/dev/null; then
    log "Installing Node.js 22..."
    dnf module reset -y nodejs >/dev/null 2>&1 || true
    dnf module disable -y nodejs >/dev/null 2>&1 || true
    curl -fsSL https://rpm.nodesource.com/setup_22.x -o "$STAGE/nodesource.sh"
    bash "$STAGE/nodesource.sh"
    dnf install -y --allowerasing nodejs
  fi
}

install_packages_apt() {
  export DEBIAN_FRONTEND=noninteractive
  log "Installing system packages..."
  apt-get update -y
  apt-get install -y ca-certificates curl openssl unzip build-essential python3
  if [ "$(node_major)" -lt 20 ]; then
    log "Installing Node.js 22..."
    curl -fsSL https://deb.nodesource.com/setup_22.x -o "$STAGE/nodesource.sh"
    bash "$STAGE/nodesource.sh"
    apt-get install -y nodejs
  fi
}

# Folder the running panel uses. Older installers kept it inside .installer-extracted.
find_live_dir() {
  local dir=""
  if [ -f "$UNIT" ]; then dir="$(sed -n 's/^WorkingDirectory=//p' "$UNIT" | head -1)"; fi
  if [ -z "$dir" ] || [ ! -f "$dir/app.js" ]; then dir="$TARGET"; fi
  if [ ! -f "$dir/app.js" ]; then dir="$TARGET/.installer-extracted/ALPM-Panel"; fi
  if [ -f "$dir/app.js" ]; then echo "$dir"; fi
}

env_value() { sed -n "s/^$1=//p" "$2" | tail -1 | tr -d "\"'\r"; }

write_unit() {
  cat > "$UNIT" <<UNITFILE
[Unit]
Description=ALPM VPS Control Panel
After=network-online.target
Wants=network-online.target

[Service]
WorkingDirectory=$TARGET
Environment=NODE_ENV=production
ExecStart=$(command -v node) $TARGET/app.js
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNITFILE
}

wait_healthy() {
  local i
  for i in $(seq 1 30); do
    if curl -fsS -m 3 -o /dev/null "http://127.0.0.1:$1/api/health" 2>/dev/null; then return 0; fi
    sleep 1
  done
  return 1
}

install_panel() {
  check_system
  mkdir -p "$(dirname "$TARGET")"
  # Beside the target, so the final move is instant.
  STAGE="$(mktemp -d "$(dirname "$TARGET")/.alpm-install.XXXXXX")"
  install_packages

  if [ -n "$LOCAL_SRC" ]; then
    log "Copying the panel from $LOCAL_SRC..."
    mkdir -p "$STAGE/src/ALPM-Panel"
    tar -C "$LOCAL_SRC" --exclude=./node_modules --exclude=./data --exclude=./.env -cf - . | tar -C "$STAGE/src/ALPM-Panel" --no-same-owner -xf -
  else
    log "Downloading the panel..."
    curl -fL --retry 3 -sS "$ZIP_URL" -o "$STAGE/panel.zip" || die "Download failed: $ZIP_URL
Check that ALPM-Panel.zip is in the main branch and the repository is public."
    unzip -q "$STAGE/panel.zip" -d "$STAGE/src" || die "ALPM-Panel.zip is damaged. Upload it again."
  fi
  local new="$STAGE/src/ALPM-Panel" f
  if [ -f "$STAGE/src/app.js" ]; then new="$STAGE/src"; fi
  for f in app.js package.json .env.example agent/install.sh public/assets/panel-core.js; do
    [ -f "$new/$f" ] || die "ALPM-Panel.zip is incomplete: $f is missing."
  done

  log "Installing panel dependencies (this can take a few minutes)..."
  (cd "$new" && npm install --omit=dev --no-audit --no-fund) || die "npm install failed. Nothing was changed on the running panel."

  # Everything above can fail without touching a running panel. The switch starts here.
  local live backup="" old_unit="$STAGE/old.service" fresh=1 port
  live="$(find_live_dir)"
  if [ -f "$UNIT" ]; then
    cp "$UNIT" "$old_unit"
    systemctl stop "$SERVICE" || true
  fi
  if [ -n "$live" ]; then
    if [ -f "$live/.env" ]; then
      cp -a "$live/.env" "$new/.env"
      fresh=0
    fi
    if [ -d "$live/data" ]; then
      rm -rf -- "$new/data"
      cp -a "$live/data" "$new/data"
    fi
  fi
  if [ ! -f "$new/.env" ]; then
    # Secrets that belong to an existing database must never be replaced silently.
    if [ -f "$new/data/atyro.sqlite" ]; then
      if [ -f "$old_unit" ]; then systemctl start "$SERVICE" || true; fi
      die "A database exists in $live but its .env is missing. Put the old .env back, then run this again."
    fi
    sed -e "s|^SESSION_SECRET=.*|SESSION_SECRET=$(openssl rand -hex 32)|" \
        -e "s|^ENCRYPTION_KEY=.*|ENCRYPTION_KEY=$(openssl rand -hex 32)|" \
        -e "s|^COOKIE_SECURE=.*|COOKIE_SECURE=auto|" "$new/.env.example" > "$new/.env"
  fi
  chmod 600 "$new/.env"
  port="$(env_value PORT "$new/.env")"
  port="${port:-3000}"

  if [ -e "$TARGET" ]; then
    backup="$TARGET.backup-$(date +%Y%m%d-%H%M%S)"
    mv -- "$TARGET" "$backup"
  fi
  mv -- "$new" "$TARGET"
  write_unit
  systemctl daemon-reload
  systemctl enable "$SERVICE" >/dev/null 2>&1 || true
  log "Starting the panel..."
  systemctl restart "$SERVICE" || true

  if ! wait_healthy "$port"; then
    journalctl -u "$SERVICE" -n 40 --no-pager 2>/dev/null || true
    systemctl stop "$SERVICE" || true
    if [ -f "$old_unit" ] && [ -n "$live" ]; then
      rm -rf -- "$TARGET.failed"
      mv -- "$TARGET" "$TARGET.failed"
      if [ -n "$backup" ]; then mv -- "$backup" "$TARGET"; fi
      cp "$old_unit" "$UNIT"
      systemctl daemon-reload
      systemctl restart "$SERVICE" || true
      die "The new version did not start, so the previous version is running again. The log is above."
    fi
    die "The panel did not start. The log is above."
  fi

  if [ -n "$backup" ]; then
    find "$backup" -name node_modules -type d -prune -exec rm -rf -- {} + 2>/dev/null || true
    chmod 700 "$backup"
  fi
  chmod 755 "$TARGET/install.sh"
  ln -sfn "$TARGET/install.sh" /usr/local/bin/alpm
  # sudo on CentOS does not look in /usr/local/bin.
  if command -v dnf >/dev/null; then ln -sfn "$TARGET/install.sh" /usr/bin/alpm; fi

  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q '^Status: active'; then
    ufw allow "$port/tcp" >/dev/null || true
  fi
  if command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd -q --permanent --add-port="$port/tcp" || true
    firewall-cmd -q --reload || true
  fi
  local ip
  ip="$(curl -4fsS -m 8 https://api.ipify.org 2>/dev/null || true)"
  if [ -z "$ip" ]; then ip="$(hostname -I 2>/dev/null | awk '{print $1}')"; fi

  printf '\n============================================================\n'
  if [ "$fresh" = 1 ]; then
    printf '  ALPM PANEL INSTALLED\n\n'
  else
    printf '  ALPM PANEL UPDATED. Your settings and data are kept.\n\n'
  fi
  printf '  Open     : http://%s:%s\n' "${ip:-YOUR_SERVER_IP}" "$port"
  if [ -n "$backup" ]; then printf '  Backup   : %s\n' "$backup"; fi
  if curl -fsS -m 5 "http://127.0.0.1:$port/api/setup/status" 2>/dev/null | grep -q '"needSetup":true'; then
    printf '\n  Create the administrator straight away. Until you do,\n  anyone who opens this address can.\n'
  fi
  printf '\n  Menu     : sudo alpm\n  Logs     : journalctl -u %s -f\n' "$SERVICE"
  printf '============================================================\n'
  printf 'If it does not open, allow TCP port %s in your VPS firewall.\n' "$port"
}

uninstall_panel() {
  check_system
  systemctl disable --now "$SERVICE" 2>/dev/null || true
  rm -f "$UNIT" /usr/local/bin/alpm
  if [ -L /usr/bin/alpm ]; then rm -f /usr/bin/alpm; fi
  systemctl daemon-reload
  echo "Panel service removed. Files and database are kept in $TARGET"
}

delete_panel() {
  check_system
  local answer=""
  echo "This permanently deletes $TARGET with its database, .env and uploads."
  read -r -p "Type DELETE to confirm: " answer < /dev/tty || true
  if [ "$answer" != DELETE ]; then echo "Cancelled."; return; fi
  uninstall_panel >/dev/null
  rm -rf -- "$TARGET"
  echo "Panel deleted. Backups, if any, are still at $TARGET.backup-*"
}

menu() {
  check_system
  local n
  while true; do
    printf '\n===== ALPM PANEL =====\n 1) Update\n 2) Restart\n 3) Stop\n 4) Status\n 5) Uninstall (keep data)\n 6) Delete everything\n 0) Exit\n'
    read -r -p "Choose: " n < /dev/tty || return 0
    # A separate process, so an error returns here instead of closing the menu.
    case "$n" in
      1) bash "$0" update || true; return 0 ;;
      2) bash "$0" restart || true ;;
      3) bash "$0" stop || true ;;
      4) bash "$0" status || true ;;
      5) bash "$0" uninstall || true; return 0 ;;
      6) bash "$0" delete || true; return 0 ;;
      0) return 0 ;;
      *) echo "Choose 0 to 6." ;;
    esac
  done
}

main() {
  local default=install
  if [ "$(basename "$0")" = alpm ]; then default=menu; fi
  case "${1:-$default}" in
    install | update) install_panel ;;
    local)
      LOCAL_SRC="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
      [ -f "$LOCAL_SRC/app.js" ] || die "Run this from inside the extracted ALPM-Panel folder."
      install_panel ;;
    menu) menu ;;
    restart) check_system; systemctl restart "$SERVICE"; echo "Panel restarted." ;;
    stop) check_system; systemctl stop "$SERVICE"; echo "Panel stopped." ;;
    status) systemctl status "$SERVICE" --no-pager || true ;;
    uninstall) uninstall_panel ;;
    delete) delete_panel ;;
    *) die "Unknown command: $1. Use update, local, restart, stop, status, uninstall or delete." ;;
  esac
}

# Last line on purpose: a half-downloaded script does nothing. exit stops bash
# from reading this file again after an update has replaced it.
main "$@"; exit
