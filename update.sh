#!/usr/bin/env bash
# ALPM Panel / VPS Agent updater
set -Eeuo pipefail

REPO_URL="https://github.com/cuteboy27/ALPM-.git"
PANEL_DIR="${ALPM_INSTALL_DIR:-/opt/ALPM-Panel}"
AGENT_CONFIG="/etc/alpm-agent.json"
TS="$(date +%Y%m%d-%H%M%S)"

log(){ printf '\n[ALPM UPDATE] %s\n' "$*"; }
fail(){ printf '\n[ALPM ERROR] %s\n' "$*" >&2; exit 1; }
need_root(){ [[ ${EUID:-$(id -u)} -eq 0 ]] || fail "Run as root: sudo bash update.sh"; }
backup_file(){ [[ -e "$1" ]] && cp -a "$1" "$1.bak.$TS"; }

update_agent(){
  [[ -f "$AGENT_CONFIG" ]] || return 1
  command -v python3 >/dev/null 2>&1 || fail "python3 is required for the VPS agent."
  local panel
  panel="$(python3 -c 'import json;print(json.load(open("/etc/alpm-agent.json")).get("panel", ""))')"
  [[ "$panel" == http://* || "$panel" == https://* ]] || fail "Invalid panel URL in $AGENT_CONFIG"
  local tmp="$(mktemp)"
  log "Downloading latest agent from $panel"
  if ! curl -fLsS --connect-timeout 10 --max-time 60 "$panel/agent-files/agent.py" -o "$tmp"; then
    rm -f "$tmp"; fail "Agent download failed. Check Panel /agent-files/agent.py (HTTP 200 required)."
  fi
  python3 -m py_compile "$tmp" || { rm -f "$tmp"; fail "Downloaded agent failed Python syntax check."; }
  backup_file /usr/local/bin/alpm-agent.py
  install -m 0755 "$tmp" /usr/local/bin/alpm-agent.py
  rm -f "$tmp" "${tmp%.py}.pyc" 2>/dev/null || true
  if systemctl list-unit-files | grep -q '^alpm-agent\.service'; then
    systemctl restart alpm-agent
    systemctl is-active --quiet alpm-agent || fail "alpm-agent service did not start; check: journalctl -u alpm-agent -n 80"
  else
    log "Agent file updated. No alpm-agent.service unit was found; not creating/replacing service configuration."
  fi
  log "VPS Agent updated successfully."
  return 0
}

find_panel_root(){
  [[ -d "$PANEL_DIR" ]] || return 1
  if [[ -f "$PANEL_DIR/package.json" ]]; then printf '%s' "$PANEL_DIR"; return 0; fi
  local found
  found="$(find "$PANEL_DIR" -maxdepth 4 -type f -name package.json -not -path '*/node_modules/*' -print -quit 2>/dev/null || true)"
  [[ -n "$found" ]] || return 1
  dirname "$found"
}

update_panel(){
  local root
  root="$(find_panel_root)" || return 1
  [[ -d "$root/.git" ]] || fail "Panel source found at $root but it is not a Git checkout. Refusing destructive replacement."
  log "Backing up environment and local database files"
  local backup="/opt/alpm-update-backup-$TS"
  mkdir -p "$backup"
  while IFS= read -r -d '' f; do
    mkdir -p "$backup/$(dirname "${f#"$root"/}")"
    cp -a "$f" "$backup/${f#"$root"/}"
  done < <(find "$root" -maxdepth 4 -type f \( -name '.env' -o -name '*.sqlite' -o -name '*.sqlite3' -o -name '*.db' \) -not -path '*/node_modules/*' -print0 2>/dev/null)
  log "Fetching and updating tracked Panel source"
  git -C "$root" fetch --all --prune
  local branch
  branch="$(git -C "$root" symbolic-ref --quiet --short HEAD || true)"
  [[ -n "$branch" ]] || branch="main"
  git -C "$root" pull --ff-only origin "$branch" || fail "Git update failed. Local changes were not overwritten."
  cd "$root"
  if [[ -f package-lock.json ]]; then npm ci --omit=dev; else npm install --omit=dev; fi
  local services
  services="$(systemctl list-unit-files --type=service --no-legend 2>/dev/null | awk '{print $1}' | grep -E '^(alpm|lpm).*\.service$' || true)"
  if [[ -n "$services" ]]; then
    while IFS= read -r service; do systemctl restart "$service"; done <<< "$services"
    log "Restarted Panel service(s): $(tr '\n' ' ' <<< "$services")"
  else
    log "No alpm/lpm systemd service detected. Source updated; restart your Panel using its existing process manager."
  fi
  log "Panel update completed. Backup: $backup"
  return 0
}

need_root
command -v curl >/dev/null 2>&1 || fail "curl is required."
command -v git >/dev/null 2>&1 || fail "git is required."

updated=0
if [[ -f "$AGENT_CONFIG" ]]; then update_agent; updated=1; fi
if [[ -d "$PANEL_DIR" ]]; then update_panel; updated=1; fi
(( updated == 1 )) || fail "No ALPM installation detected. Expected $AGENT_CONFIG (Agent) or $PANEL_DIR (Panel)."
log "Update finished."
