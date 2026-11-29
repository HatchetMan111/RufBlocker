#!/usr/bin/env bash
# ==============================================================================
# RufBlocker - LXC Installer (Proxmox VE)
#
# Erstellt einen LXC auf Proxmox, installiert RufBlocker (FastAPI + React-UI)
# und richtet einen reboot-sicheren systemd-Service ein.
#
# Einzeiler auf dem Proxmox-Host:
#   bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/RufBlocker/main/install/rufblocker.sh)"
#
# Anpassbar per Environment-Variablen, z.B.:
#   CT_ID=200 CT_PASSWORD=geheim bash -c "$(wget -qLO - ...)"
#
# Debug-Modus bei Problemen:
#   bash -x rufblocker.sh 2>&1 | tee install-debug.log
# ==============================================================================

# ---------- Variablen (Community-Scripts-Konvention) ---------------------------
APP_NAME="rufblocker"
SCRIPT_VERSION="v1.3.3"
REPO_URL="${REPO_URL:-https://github.com/HatchetMan111/RufBlocker.git}"
REPO_BRANCH="${REPO_BRANCH:-main}"
WEB_PORT="${WEB_PORT:-8181}"
CT_ID="${CT_ID:-}"
CT_PASSWORD="${CT_PASSWORD:-$(tr -dc 'a-zA-Z0-9' < /dev/urandom | head -c 16)}"
PCT_STORAGE="${PCT_STORAGE:-}"          # leer = automatisch (Thin-Pool bevorzugt)
PCT_BRIDGE="${PCT_BRIDGE:-vmbr0}"
CT_CPU="${CT_CPU:-1}"
CT_RAM="${CT_RAM:-512}"                 # MiB
CT_DISK="${CT_DISK:-4}"                 # GiB (UI-Build braucht Node Platz)
CT_TEMPLATE="${CT_TEMPLATE:-}"          # leer = neuestes Debian-12-Template
VERBOSE="${VERBOSE:-1}"

# ---------- Setup --------------------------------------------------------------
set -euo pipefail
trap 'handle_error $? $LINENO' EXIT

YW=$(echo "\033[33m"); RD=$(echo "\033[01;31m"); GN=$(echo "\033[1;92m"); CL=$(echo "\033[m")
header_info() {
  clear
  echo -e "${RD}
  ______              __     ________          __
  |  _  \ _   _  __ _ _\ \   / /|  ___|   ___  _ | |
  | |_) || | | |/ _\ | /  \ / / | |_     / _ \| || |
  |  _ < | |_| | (_| |/ \  V /  |  _| _ | (_) |      |
  |_| \_\ \__, |\__,_|/_/\_/   |_|   (_) \___/ \__/|_|
          |___/  Spam-Blocklisten für FRITZ!Box${CL}"
}
handle_error() {
  if [ "$1" -ne 0 ]; then
    echo -e "\n${RD}================ FEHLER (Exit $1, Zeile $2) ================${CL}"
    echo -e "${RD}Vollständige Fehlermeldung ist oben im Output zu finden.${CL}"
    echo -e "Debug-Wiederholung mit komplettem Trace:"
    echo -e "  ${YW}bash -x <(wget -qO- https://raw.githubusercontent.com/HatchetMan111/RufBlocker/main/install/rufblocker.sh) 2>&1 | tee install-debug.log${CL}"
    echo -e "Relevante Logs im Container:  journalctl -u ${APP_NAME} -n 100 --no-pager"
  fi
  exit "$1"
}
msg_info()    { echo -e "${GN}[INFO]${CL} $1"; }
msg_ok()      { echo -e "${YW}[ OK ]${CL} $1"; }
msg_error()   { echo -e "${RD}[FAIL]${CL} $1"; }

header_info
echo -e "${GN} RufBlocker Installer ${SCRIPT_VERSION} ${CL}\n"
check_root() {
  if [ "$(id -u)" -ne 0 ]; then msg_error "Bitte als Root auf dem Proxmox-Host ausführen."; exit 1; fi
}
pve_check() {
  if ! pveversion >/dev/null 2>&1; then msg_error "Dieses Script läuft nur auf einem Proxmox-VE-Host."; exit 1; fi
}
next_ct_id() {
  if [ -z "${CT_ID}" ]; then CT_ID=$(pvesh get /cluster/nextid); fi
  msg_ok "Nächste freie CT-ID: ${CT_ID}"
}
select_storage() {
  # Bevorzugt Thin-Pools (lvmthin/zfs-thin/btrfs), nie Host-Root-Dir (local).
  # Nutzt python3 (auf jedem PVE-Host vorhanden), kein jq noetig.
  if [ -n "${PCT_STORAGE}" ]; then echo "${PCT_STORAGE}"; return; fi
  pvesh get /storage --output json 2>/dev/null | python3 -c "
import sys, json
items = json.load(sys.stdin)
def ok(s):
    c = s.get('content', '')
    return ('rootdir' in c) if isinstance(c, (str, list)) else False
pools = [s['storage'] for s in items
         if s.get('type') in ('lvmthin', 'zfspool', 'btrfs') and ok(s)]
if pools:
    print(pools[0]); sys.exit(0)
others = [s['storage'] for s in items if ok(s) and s.get('storage') != 'local']
print(others[0] if others else 'local')
" 2>/dev/null || echo local
}
find_vztmpl_storage() {
  # Storage mit Content-Typ 'vztmpl' (Container-Template) suchen, 'local' bevorzugt.
  # Nutzt python3 (auf jedem PVE-Host vorhanden).
  pvesh get /storage --output json 2>/dev/null | python3 -c "
import sys, json
items = json.load(sys.stdin)
def ok(s):
    c = s.get('content', '')
    return ('vztmpl' in c) if isinstance(c, (str, list)) else False
cands = [s['storage'] for s in items if ok(s)]
print('local' if 'local' in cands else (cands[0] if cands else 'local'))
" 2>/dev/null || echo local
}
find_template() {
  if [ -n "${CT_TEMPLATE}" ]; then return; fi
  # Robust gegen alle bekannten pveam-Ausgabeformate:
  # Token mit oder ohne "vztmpl/"-Praefix, Debian 12 bevorzugt, Fallback 13/11.
  # CT_TEMPLATE wird am Ende die volle Volume-ID: <storage>:vztmpl/<datei>
  local candidates sel tmpl_file dl_stor dl_out
  # Bereits heruntergeladene Templates behalten ihre Storage-ID (local:vztmpl/...)
  candidates=$(pveam list local 2>/dev/null \
    | awk '{for(i=1;i<=NF;i++) if($i ~ /debian-1[0-9]/ && $i ~ /-standard_/ && $i ~ /:vztmpl\//) {print $i}}' | sort -u)
  if [ -z "${candidates}" ]; then
    msg_info "Kein lokales Debian-Template - hole Template-Liste …"
    if ! pveam update >/dev/null 2>&1; then
      msg_error "WARNUNG: 'pveam update' meldete einen Fehler - Liste evtl. unvollstaendig."
    fi
    candidates=$(pveam available --section system 2>/dev/null \
      | awk '{for(i=1;i<=NF;i++) if($i ~ /debian-1[0-9]/ && $i ~ /-standard_/) {
               sub(/^.*vztmpl\//,"",$i); if($i !~ /^debian-/) next; print $i }}' | sort -u)
    if [ -n "${candidates}" ]; then
      sel=$(grep -E '^debian-12' <<<"${candidates}" | sort -V | tail -1)
      [ -z "${sel}" ] && sel=$(grep -E '^debian-13' <<<"${candidates}" | sort -V | tail -1)
      [ -z "${sel}" ] && sel=$(grep -E '^debian-11' <<<"${candidates}" | sort -V | tail -1)
      [ -z "${sel}" ] && sel=$(tail -1 <<<"${candidates}")
      dl_stor=$(find_vztmpl_storage)
      msg_info "Lade Template ${sel} nach Storage '${dl_stor}' herunter …"
      if dl_out=$(pveam download "${dl_stor}" "${sel}" 2>&1); then
        CT_TEMPLATE="${dl_stor}:vztmpl/${sel}"
      elif dl_out=$(pveam download "${dl_stor}" "vztmpl/${sel}" 2>&1); then
        # Manche PVE-Versionen wollen das Praefix mit dabei
        CT_TEMPLATE="${dl_stor}:vztmpl/${sel}"
      else
        msg_error "Template-Download fehlgeschlagen. Original-Fehler von pveam:"
        echo "${dl_out}"
        msg_error "Haeufige Ursachen:"
        msg_error " 1) Storage '${dl_stor}' hat den Inhaltstyp 'Container template' (vztmpl) nicht aktiviert"
        msg_error "    -> Datacenter -> Storage -> ${dl_stor} -> 'Inhalt' -> Haken bei 'Container template', dann neu starten."
        msg_error " 2) Kein Platz auf ${dl_stor} (Template braucht ca. 150 MB)."
        exit 1
      fi
    fi
  else
    CT_TEMPLATE=$(grep -E 'vztmpl/debian-12' <<<"${candidates}" | sort -V | tail -1)
    [ -z "${CT_TEMPLATE}" ] && CT_TEMPLATE=$(tail -1 <<<"${candidates}")
  fi
  if [ -z "${CT_TEMPLATE}" ]; then
    msg_error "Kein Debian-Template gefunden. Debug-Ausgabe von 'pveam available':"
    pveam available --section system 2>&1 | head -20 || true
    msg_error "Falls dort ein Debian-Template steht: Neustart mit CT_TEMPLATE=vztmpl/<Name>."
    exit 1
  fi
  msg_ok "Template: ${CT_TEMPLATE}"
}

check_root; pve_check; next_ct_id; find_template
STORAGE=$(select_storage)
msg_ok "Storage (Thin-Pool bevorzugt): ${STORAGE}"

# ---------- Existierenden Container erkennen (Idempotenz) ---------------------
if pct status "${CT_ID}" >/dev/null 2>&1; then
  msg_info "CT ${CT_ID} existiert bereits – aktualisiere nur die App im Container …"
  pct exec "${CT_ID}" -- bash -c "REPO_URL='${REPO_URL}' REPO_BRANCH='${REPO_BRANCH}' bash /opt/rufblocker/scripts/update.sh" \
    || { msg_error "Update im Container fehlgeschlagen (s.o.)."; exit 1; }
  pct exec "${CT_ID}" -- systemctl is-active "${APP_NAME}" >/dev/null
  CT_IP=$(pct exec "${CT_ID}" -- hostname -I | awk '{print $1}')
  msg_ok "RufBlocker aktualisiert: http://${CT_IP}:${WEB_PORT}"
  exit 0
fi

# ---------- Container erstellen ------------------------------------------------
msg_info "Erstelle LXC ${CT_ID} (${CT_CPU} vCPU, ${CT_RAM} MiB RAM, ${CT_DISK} GiB auf ${STORAGE}) …"
pct create "${CT_ID}" "${CT_TEMPLATE}" \
  --hostname "${APP_NAME}" \
  --cores "${CT_CPU}" \
  --memory "${CT_RAM}" \
  --swap 256 \
  --rootfs "${STORAGE}:$((CT_DISK))" \
  --net0 "name=eth0,bridge=${PCT_BRIDGE},ip=dhcp,firewall=0" \
  --unprivileged 1 \
  --features "nesting=1" \
  --onboot 1 \
  --password "${CT_PASSWORD}" \
  --start 1 >/dev/null

msg_info "Warte auf Netzwerk im Container …"
for i in $(seq 1 30); do
  if pct exec "${CT_ID}" -- bash -c "ip route get 1.1.1.1" >/dev/null 2>&1; then break; fi
  sleep 2
done
CT_IP=$(pct exec "${CT_ID}" -- hostname -I | awk '{print $1}')
msg_ok "Container ${APP_NAME} läuft, IP: ${CT_IP}"

# ---------- App im Container installieren --------------------------------------
msg_info "Installiere Abhängigkeiten + RufBlocker im Container …"
pct exec "${CT_ID}" -- bash -c "set -euo pipefail
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq python3 python3-pip python3-venv git curl ca-certificates nodejs npm >/dev/null
  python3 -m venv /opt/rufblocker-venv
  /opt/rufblocker-venv/bin/pip install --quiet --upgrade pip
  /opt/rufblocker-venv/bin/pip install --quiet fastapi 'uvicorn[standard]'
  git clone --depth 1 -b '${REPO_BRANCH}' '${REPO_URL}' /opt/rufblocker
  cd /opt/rufblocker
  echo '>>> Baue React-UI …'
  cd ui
  npm install --no-audit --no-fund >/dev/null 2>&1
  if npm run build 2>&1; then
    echo '>>> UI gebaut.'
  else
    echo '>>> WARNUNG: UI-Build fehlgeschlagen - Backend/API laeuft trotzdem (Fallback-Seite).'
    echo '>>>          Details oben; Spaeter behebbar mit: cd /opt/rufblocker/ui && npm install && npm run build'
  fi
  cd ..
  echo '>>> Installiere Service …'
  mkdir -p /etc/rufblocker /var/lib/rufblocker
  [ -f /etc/rufblocker/sources.txt ] || cp deploy/sources.example.txt /etc/rufblocker/sources.txt
  [ -f /etc/rufblocker/boxes.json ]   || cp deploy/boxes.example.json /etc/rufblocker/boxes.json
  sed -i 's|^ExecStart=.*|ExecStart=/opt/rufblocker-venv/bin/python -m uvicorn main:app --host 0.0.0.0 --port ${WEB_PORT}|' deploy/rufblocker.service
  sed -i 's|^Environment=PORT=.*|Environment=PORT=${WEB_PORT}|' deploy/rufblocker.service
  sed -i 's|^WorkingDirectory=.*|WorkingDirectory=/opt/rufblocker/app|' deploy/rufblocker.service
  cp deploy/rufblocker.service /etc/systemd/system/rufblocker.service
  systemctl daemon-reload
  systemctl enable rufblocker.service >/dev/null
  systemctl restart rufblocker.service
" || { msg_error "Installation im Container fehlgeschlagen – vollständiger Trace oben. Debug: pct exec ${CT_ID} -- journalctl -u ${APP_NAME} -n 100 --no-pager"; exit 1; }

# ---------- Verifikation --------------------------------------------------------
msg_info "Verifikation: Service-Status …"
sleep 5
pct exec "${CT_ID}" -- systemctl is-active "${APP_NAME}" >/dev/null \
  || { msg_error "Service nicht aktiv:"; pct exec "${CT_ID}" -- journalctl -u "${APP_NAME}" -n 100 --no-pager; exit 1; }
msg_ok "Service aktiv (systemctl is-active)."

msg_info "Verifikation: HTTP-Check auf localhost:${WEB_PORT} …"
for i in $(seq 1 15); do
  if pct exec "${CT_ID}" -- curl -fsS "http://localhost:${WEB_PORT}/api/status" >/dev/null 2>&1; then break; fi
  sleep 2
done
HTTP=$(pct exec "${CT_ID}" -- curl -fsS "http://localhost:${WEB_PORT}/api/status" 2>&1) \
  || { msg_error "Web-UI antwortet nicht. Logs:"; pct exec "${CT_ID}" -- journalctl -u "${APP_NAME}" -n 100 --no-pager; exit 1; }
msg_ok "HTTP-Check erfolgreich: $(echo "${HTTP}" | head -c 120) …"

msg_info "Verifikation: Erster Blocklist-Sync …"
pct exec "${CT_ID}" -- curl -fsS -X POST "http://localhost:${WEB_PORT}/api/refresh" >/dev/null \
  || msg_error "Erster Sync fehlgeschlagen (Netz? Quellen erreichbar?). Details: UI → Quell-Fehler."

# ---------- Fertig --------------------------------------------------------------
header_info
echo -e "${GN}============================================================${CL}
 RufBlocker ist bereit! 🛡️

 Web-UI:        ${YW}http://${CT_IP}:${WEB_PORT}${CL}
 Blockliste:    ${YW}http://${CT_IP}:${WEB_PORT}/blocklist.txt${CL}
 Telefonbuch-XML: ${YW}http://${CT_IP}:${WEB_PORT}/blocklist.xml${CL}

 CT-ID:          ${CT_ID} (Name: ${APP_NAME}, onboot=1, Storage: ${STORAGE})
 Root-Passwort:  ${CT_PASSWORD}

 Nächste Schritte im LXC:
   - /etc/rufblocker/boxes.json      → FRITZ!Box-Zugangsdaten eintragen
   - /etc/rufblocker/sources.txt     → eigene Quellen (optional)
   - dann:  pct exec ${CT_ID} -- curl -X POST http://localhost:${WEB_PORT}/api/refresh

 FRITZ!Box: Telefonie → Telefonbuch → RufBlocker-Einträge als Rufsperre nutzen,
 oder die XML-URL als Online-Telefonbuch abonnieren.
${GN}============================================================${CL}"
trap - EXIT
