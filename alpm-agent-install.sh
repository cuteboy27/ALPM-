#!/usr/bin/env bash
set -Eeuo pipefail
PANEL=""; TOKEN=""; NAME="$(hostname)"
while [[ $# -gt 0 ]]; do case "$1" in --panel) PANEL="$2"; shift 2;; --token) TOKEN="$2"; shift 2;; --name) NAME="$2"; shift 2;; *) echo "Unknown argument: $1"; exit 2;; esac; done
[[ $EUID -eq 0 ]] || { echo 'Run as root'; exit 1; }
[[ -n "$PANEL" && -n "$TOKEN" ]] || { echo 'Usage: install.sh --panel https://panel.example.com --token ONE_TIME_TOKEN [--name VPS-NAME]'; exit 2; }
command -v python3 >/dev/null || { apt-get update && apt-get install -y python3; }
mkdir -p /opt/alpm-agent
python3 - "$PANEL" "$TOKEN" "$NAME" <<'PY'
import json,sys,urllib.request
panel,token,name=sys.argv[1:]
req=urllib.request.Request(panel.rstrip('/')+'/api/agent/enroll',data=json.dumps({'token':token,'name':name}).encode(),headers={'Content-Type':'application/json'},method='POST')
with urllib.request.urlopen(req,timeout=20) as r: result=json.load(r)
open('/etc/alpm-agent.json','w').write(json.dumps({'panel':panel,'secret':result['secret'],'name':name}))
PY
chmod 600 /etc/alpm-agent.json
curl -fL --retry 3 --retry-delay 2 "$PANEL/agent-files/agent.py" -o /opt/alpm-agent/agent.py || { echo "Agent download failed: check the panel /agent-files route and reverse-proxy permissions (HTTP 403)."; exit 1; }
chmod 755 /opt/alpm-agent/agent.py
cat >/etc/systemd/system/alpm-agent.service <<'UNIT'
[Unit]
Description=ALPM Generic VPS Node Agent
After=network-online.target
Wants=network-online.target
[Service]
Type=simple
ExecStart=/usr/bin/python3 /opt/alpm-agent/agent.py
Restart=always
RestartSec=5
User=root
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/etc/alpm-agent.json
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now alpm-agent
printf '\nALPM agent installed. Check: systemctl status alpm-agent\n'
