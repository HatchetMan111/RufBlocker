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
# Modi:
#   (ohne Optionen)   Installation - oder Update, falls der CT schon existiert
#   --status          Status des RufBlocker-CT anzeigen
#   --uninstall       RufBlocker im CT deinstallieren
#   --id <CTID>       CT-ID explizit angeben (sonst automatisch ermitteln)
#   --help            Hilfe anzeigen
#
# Anpassbar per Environment-Variablen, z.B.:
#   CT_ID=200 CT_PASSWORD=geheim bash -c "$(wget -qLO - ...)"
#
# Debug-Modus bei Problemen (vollständiger Trace):
#   wget -qO /tmp/rufblocker-debug.sh https://raw.githubusercontent.com/HatchetMan111/RufBlocker/main/install/rufblocker.sh
#   bash -x /tmp/rufblocker-debug.sh 2>&1 | tee install-debug.log
# ==============================================================================

# ---------- Variablen (Community-Scripts-Konvention) ---------------------------
APP_NAME="rufblocker"
SCRIPT_VERSION="v1.4.1"
SCRIPT_URL="https://raw.githubusercontent.com/HatchetMan111/RufBlocker/main/install/rufblocker.sh"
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
CT_TEMPLATE="${CT_TEMPLATE:-}"          # leer = neuestes Debian-12-Template (Host-Arch)
MODE="install"                          # install | status | uninstall
ARCH=""

# ---------- Setup --------------------------------------------------------------
set -Eeuo pipefail
trap 'handle_error $? $LINENO' ERR

YW=$(printf '\033[33m'); RD=$(printf '\033[01;31m'); GN=$(printf '\033[1;92m'); CL=$(printf '\033[m')
header_info() {
  clear >/dev/null 2>&1 || true
  echo -e "${RD}
  ______              __     ________          __
  |  _  \ _   _  __ _ _\ \   / /|  ___|   ___  _ | |
  | |_) || | | |/ _\ | /  \ / / | |_     / _ \| || |
  |  _ < | |_| | (_| |/ \  V /  |  _| _ | (_) |      |
  |_| \_\ \__, |\__,_|/_/\_/   |_|   (_) \___/ \__/|_|
          |___/  Spam-Blocklisten für FRITZ!Box${CL}"
}
handle_error() {
  # ERR-Trap: $1 = Exit-Code, $2 = Zeile des fehlgeschlagenen Befehls
  # (funktioniert nur zuverlaessig bei Ausfuehrung aus einer echten Datei -
  #  deshalb unten der Debug-Hinweis mit wget in eine Temp-Datei statt <(...))
  if [ "${1}" -ne 0 ]; then
    echo -e "\n${RD}================ FEHLER (Exit ${1}, Zeile ${2}) ================${CL}"
    echo -e "${RD}Vollständige Fehlermeldung ist oben im Output zu finden.${CL}"
    echo -e "Debug-Wiederholung mit komplettem Trace:"
    echo -e "  ${YW}wget -qO /tmp/rufblocker-debug.sh ${SCRIPT_URL} && bash -x /tmp/rufblocker-debug.sh 2>&1 | tee install-debug.log${CL}"
    echo -e "Logs im Container (falls CT existiert):  pct exec ${CT_ID:-'<CTID>'} -- journalctl -u ${APP_NAME} -n 100 --no-pager"
    echo -e "Installer-Version: ${SCRIPT_VERSION}"
  fi
}
msg_info()    { echo -e "${GN}[INFO]${CL} $1"; }
msg_ok()      { echo -e "${YW}[ OK ]${CL} $1"; }
msg_warn()    { echo -e "${YW}[WARN]${CL} $1"; }
msg_error()   { echo -e "${RD}[FAIL]${CL} $1"; }

# ---------- Argumente ----------------------------------------------------------
usage() {
  cat <<EOF
RufBlocker Installer ${SCRIPT_VERSION}

  bash -c "\$(wget -qLO - ${SCRIPT_URL})" [Optionen]

Optionen:
  (keine)      Installieren - oder Update, falls der CT schon existiert
  --update     Wie oben (Update ausdruecken)
  --status     Status des RufBlocker-CT anzeigen
  --uninstall  RufBlocker im CT deinstallieren (im Terminal beantworten: j = Daten behalten, d = alles loeschen)
  --id <CTID>  CT-ID explizit angeben (sonst automatisch ueber den Hostnamen '${APP_NAME}' ermitteln)

Environment-Variablen: CT_ID, CT_PASSWORD, WEB_PORT, CT_CPU, CT_RAM, CT_DISK,
                       PCT_STORAGE, PCT_BRIDGE, CT_TEMPLATE
Beispiel:
  CT_ID=200 WEB_PORT=8090 bash -c "\$(wget -qLO - ${SCRIPT_URL})"
EOF
}
parse_args() {
  # Grube: bash -c "<script>" -- --option belegt $0 mit "--" - dann als erstes Arg aufnehmen
  if [[ "${0}" == -* ]]; then set -- "${0}" "$@"; fi
  while [ $# -gt 0 ]; do
    case "$1" in
      --) shift ;;
      -h|--help) usage; exit 0 ;;
      -s|--status) MODE="status"; shift ;;
      -u|--uninstall) MODE="uninstall"; shift ;;
      --update) MODE="install"; shift ;;
      --id)
        if [ $# -lt 2 ]; then msg_error "--id braucht eine CT-ID (z.B. --id 105)."; exit 1; fi
        CT_ID="$2"; shift 2 ;;
      *) msg_error "Unbekannte Option: '$1'"; echo; usage; exit 1 ;;
    esac
  done
}

# ---------- Grundpruefungen -----------------------------------------------------
check_root() {
  if [ "$(id -u)" -ne 0 ]; then msg_error "Bitte als Root auf dem Proxmox-Host ausführen."; exit 1; fi
}
pve_check() {
  if ! pveversion >/dev/null 2>&1; then msg_error "Dieses Script läuft nur auf einem Proxmox-VE-Host."; exit 1; fi
}
host_arch() {
  # Host-Architektur ermitteln (dpkg bevorzugt, uname als Fallback)
  local a=""
  a=$(dpkg --print-architecture 2>/dev/null || true)
  if [ -z "${a}" ]; then a=$(uname -m 2>/dev/null || true); fi
  case "${a}" in
    x86_64|amd64)   echo "amd64" ;;
    aarch64|arm64)  echo "arm64" ;;
    *)              echo "${a}" ;;
  esac
}
next_ct_id() {
  if [ -z "${CT_ID}" ]; then CT_ID=$(pvesh get /cluster/nextid); fi
  msg_ok "Nächste freie CT-ID: ${CT_ID}"
}
select_storage() {
  # Bevorzugt Thin-Pools (lvmthin/zfs-thin/btrfs), nie Host-Root-Dir (local).
  # Nutzt python3 (auf jedem PVE-Host vorhanden), kein jq noetig.
  if [ -n "${PCT_STORAGE}" ]; then echo "${PCT_STORAGE}"; return 0; fi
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
find_ct_id() {
  # CT per --id, sonst per Hostnamen in pct list (Name = letzte Spalte),
  # sonst per pct config hostname-Fallback.
  if [ -n "${CT_ID}" ]; then echo "${CT_ID}"; return 0; fi
  local id=""
  id=$(pct list 2>/dev/null | awk -v n="${APP_NAME}" 'NR>1 && $NF == n {print $1; exit}' || true)
  if [ -z "${id}" ]; then
    local v
    for v in $(pct list 2>/dev/null | awk 'NR>1 {print $1}' || true); do
      if [ "$(pct config "${v}" 2>/dev/null | awk -F': ' '/^hostname:/ {print $2}')" = "${APP_NAME}" ]; then
        id="${v}"; break
      fi
    done
  fi
  if [ -z "${id}" ]; then
    msg_error "Kein RufBlocker-CT gefunden (Hostname '${APP_NAME}'). Mit --id <CTID> explizit angeben."
    exit 1
  fi
  echo "${id}"
}
ensure_ct_running() {
  # pct exec auf gestopptem CT -> Exit 255 - deshalb vorher aktiv starten.
  local st
  st=$(pct status "${CT_ID}" 2>&1 || true)
  if [[ "${st}" == *"status: running"* ]]; then return 0; fi
  msg_info "CT ${CT_ID} ist gestoppt - starte …"
  if ! pct start "${CT_ID}" 2>/dev/null; then
    msg_error "CT ${CT_ID} konnte nicht gestartet werden."
    exit 1
  fi
  for _ in $(seq 1 30); do
    if pct exec "${CT_ID}" -- bash -c "ip route get 1.1.1.1" >/dev/null 2>&1; then
      msg_ok "CT ${CT_ID} gestartet."
      return 0
    fi
    sleep 2
  done
  msg_error "CT ${CT_ID} startet nicht / kein Netzwerk nach 60s."
  msg_error "Manuell pruefen:  pct status ${CT_ID}"
  exit 1
}
verify_ct_started() {
  # pct create --start 1 meldet Exit 0, auch wenn der Spawn scheitert
  # (z.B. arm64-Template auf amd64-Host) - deshalb aktiv nachpruefen.
  local st
  if ! st=$(pct status "${CT_ID}" 2>&1); then
    msg_error "pct status ${CT_ID} fehlgeschlagen: ${st}"
    exit 1
  fi
  if [[ "${st}" != *"status: running"* ]]; then
    msg_error "CT ${CT_ID} laeuft nicht nach pct create --start 1 (Status: ${st})."
    msg_error "Haeufigste Ursache: Template mit falscher Architektur (Host-Arch: ${ARCH:-unbekannt})."
    msg_error "Fix:  pct destroy ${CT_ID}   und Installer erneut ausfuehren,"
    msg_error "      ggf. mit CT_TEMPLATE=local:vztmpl/<datei>_<arch>.tar.zst"
    exit 1
  fi
  msg_ok "CT ${CT_ID} gestartet."
}
wait_ct_network() {
  # IP-Poll: Container könnte gerade erst gebootet haben (DHCP-Race).
  local ok=0
  for _ in $(seq 1 30); do
    if pct exec "${CT_ID}" -- bash -c "ip route get 1.1.1.1" >/dev/null 2>&1; then ok=1; break; fi
    sleep 2
  done
  if [ "${ok}" -ne 1 ]; then
    msg_error "CT ${CT_ID} hat nach 60s kein Netzwerk (DHCP/DNS-Race?)."
    msg_error "Manuell pruefen:  pct exec ${CT_ID} -- bash -c 'ip route get 1.1.1.1'   |   pct status ${CT_ID}"
    return 1
  fi
  return 0
}
get_ct_ip() {
  pct exec "${CT_ID}" -- hostname -I 2>/dev/null | awk '{print $1}' || true
}

# ---------- Template-Auswahl -----------------------------------------------------
find_template() {
  if [ -n "${CT_TEMPLATE}" ]; then
    msg_ok "Template (manuell): ${CT_TEMPLATE}"
    return 0
  fi
  local candidates sel dl_stor dl_out dl_rc ver
  local sel_list=()
  # 1) Bereits heruntergeladene Templates (lokal, zur Host-Architektur passend).
  #    Filter auf _<arch>.tar.zst ist Pflicht: sort -V kann sonst arm64 vor amd64 waehlen.
  candidates=$(pveam list local 2>/dev/null \
    | awk -v arch="${ARCH}" '{for(i=1;i<=NF;i++) if($i ~ /debian-1[0-9]-standard_/ && $i ~ /:vztmpl\// && $i ~ ("_" arch "[.]tar[.]zst$")) print $i}' \
    | sort -u || true)
  if [ -n "${candidates}" ]; then
    CT_TEMPLATE=$(grep -E ':vztmpl/debian-12' <<<"${candidates}" | sort -V | tail -1 || true)
    [ -z "${CT_TEMPLATE}" ] && CT_TEMPLATE=$(grep -E ':vztmpl/debian-13' <<<"${candidates}" | sort -V | tail -1 || true)
    [ -z "${CT_TEMPLATE}" ] && CT_TEMPLATE=$(grep -E ':vztmpl/debian-11' <<<"${candidates}" | sort -V | tail -1 || true)
    [ -z "${CT_TEMPLATE}" ] && CT_TEMPLATE=$(tail -1 <<<"${candidates}" || true)
    msg_ok "Template (lokal gefunden): ${CT_TEMPLATE}"
    return 0
  fi
  # 2) Kein lokales Template: Liste aktualisieren und aus dem Index waehlen.
  msg_info "Kein lokales Debian-${ARCH}-Template - hole Template-Liste …"
  if ! pveam update >/dev/null 2>&1; then
    msg_warn "'pveam update' meldete einen Fehler - nutze (ggf. aeltere) Cache-Liste weiter."
  fi
  candidates=$(pveam available --section system 2>/dev/null \
    | awk -v arch="${ARCH}" '{for(i=1;i<=NF;i++) if($i ~ /debian-1[0-9]-standard_/ && $i ~ ("_" arch "[.]tar[.]zst$")) { sub(/^.*vztmpl\//,"",$i); if($i !~ /^debian-/) next; print $i }}' \
    | sort -u || true)
  if [ -z "${candidates}" ]; then
    msg_error "Kein Debian-Template fuer Architektur '${ARCH}' gefunden (pveam available)."
    msg_error "Manuell pruefen:  pveam update && pveam available --section system"
    msg_error "Oder Template manuell setzen:  CT_TEMPLATE=local:vztmpl/<datei> setzen und Installer erneut ausfuehren."
    exit 1
  fi
  # Kandidaten in Prioritaet: Debian 12 -> 13 -> 11; erster erfolgreicher Download gewinnt.
  for ver in 12 13 11; do
    sel=$(grep -E "^debian-${ver}" <<<"${candidates}" | sort -V | tail -1 || true)
    if [ -n "${sel}" ]; then sel_list+=("${sel}"); fi
  done
  if [ "${#sel_list[@]}" -eq 0 ]; then sel_list+=("$(tail -1 <<<"${candidates}" || true)"); fi
  dl_stor=$(find_vztmpl_storage)
  for sel in "${sel_list[@]}"; do
    msg_info "Lade Template ${sel} nach Storage '${dl_stor}' herunter …"
    dl_rc=0; dl_out=$(pveam download "${dl_stor}" "${sel}" 2>&1) || dl_rc=$?
    if [ "${dl_rc}" -eq 0 ]; then
      CT_TEMPLATE="${dl_stor}:vztmpl/${sel}"
      msg_ok "Template: ${CT_TEMPLATE}"
      return 0
    fi
    # Manche PVE-Versionen wollen das vztmpl/-Praefix mit dabei - nur versuchen,
    # wenn pveam explizit die Vorlage nicht im Index findet (sonst Nettzwerk-Problem).
    if echo "${dl_out}" | grep -q "no such template"; then
      dl_rc=0; dl_out=$(pveam download "${dl_stor}" "vztmpl/${sel}" 2>&1) || dl_rc=$?
      if [ "${dl_rc}" -eq 0 ]; then
        CT_TEMPLATE="${dl_stor}:vztmpl/${sel}"
        msg_ok "Template (mit vztmpl/-Praefix): ${CT_TEMPLATE}"
        return 0
      fi
    fi
    msg_warn "Download von '${sel}' fehlgeschlagen: ${dl_out}"
    msg_warn "Pruefe naechsten Kandidaten …"
  done
  msg_error "Template-Download fehlgeschlagen (alle Kandidaten: ${sel_list[*]})."
  msg_error "Diagnose:"
  if getent hosts download.proxmox.com >/dev/null 2>&1; then
    msg_ok "DNS ok - download.proxmox.com ist aufoesbar."
  else
    msg_error "DNS-Problem: download.proxmox.com nicht aufoesbar (Host-DNS pruefen: cat /etc/resolv.conf)."
  fi
  msg_error "Platz auf Host-Root (Storage 'local', Template braucht ca. 150 MB):"
  df -h /var/lib/vz 2>/dev/null || true
  msg_error "Haeufige Ursachen:"
  msg_error " 1) DNS/Netzwerk des Hosts (AdGuard/Pi-hole?) - Test:  wget -qO- http://download.proxmox.com/robots.txt | head -1"
  msg_error " 2) Storage '${dl_stor}' ohne Inhaltstyp 'Container template' (Datacenter -> Storage -> ${dl_stor} -> Inhalt)."
  msg_error " 3) Kein Platz (Template ca. 150 MB)."
  msg_error " 4) Manuelles Template:  CT_TEMPLATE=local:vztmpl/<datei> setzen und Installer erneut ausfuehren."
  exit 1
}

# ---------- App im Container installieren ----------------------------------------
install_app_in_ct() {
  # Inner-Script als Datei ins CT pushen und mit Log-Mitschnitt ausfuehren.
  # Bei Fehlschlag zeigt der Host die letzten Logzeilen (statt stiller FAIL).
  msg_info "Installiere Abhängigkeiten + RufBlocker im Container …"
  local inner_file
  inner_file=$(mktemp)
  cat > "${inner_file}" <<'INNEREOF'
#!/usr/bin/env bash
# RufBlocker Inner-Install - laeuft im CT. Werte kommen via env:
#   APP_NAME, REPO_URL, REPO_BRANCH, WEB_PORT
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive LC_ALL=C LANG=C

LOG_TAG="[rufblocker-inner]"
echo "${LOG_TAG} Start (WEB_PORT=${WEB_PORT})"

# ---------- DNS: checken und notfalls reparieren --------------------------------
# Debian-Template + flaky DHCP-DNS: apt stirbt mit 'Temporary failure resolving',
# obwohl das Netz gruen war. Dann: resolv.conf mit einem funktionierenden
# Nameserver reparieren (aktuelle NS, Gateway, oeffentliche Resolver testen).
dns_ok() { timeout 6 getent hosts deb.debian.org >/dev/null 2>&1; }
if ! dns_ok; then
  echo "${LOG_TAG} DNS schlaegt fehl - repariere resolv.conf ..."
  cp /etc/resolv.conf /etc/resolv.conf.rufblocker-orig 2>/dev/null || true
  dns_candidates() {
    awk '/^nameserver /{print $2}' /etc/resolv.conf 2>/dev/null || true
    ip route 2>/dev/null | awk '/^default/{print $3}' || true
    echo "1.1.1.1"; echo "8.8.8.8"
  }
  USED_NS=""
  for ns in $(dns_candidates | awk 'NF && !seen[$0]++'); do
    printf 'nameserver %s\n' "${ns}" > /etc/resolv.conf
    if dns_ok && { sleep 2; dns_ok; }; then USED_NS="${ns}"; break; fi
  done
  if [ -n "${USED_NS}" ]; then
    : > /etc/resolv.conf
    printf 'nameserver %s\n' "${USED_NS}" >> /etc/resolv.conf
    for ns in $(dns_candidates | awk 'NF && !seen[$0]++'); do
      [ "${ns}" = "${USED_NS}" ] || printf 'nameserver %s\n' "${ns}" >> /etc/resolv.conf
    done
    echo "${LOG_TAG} DNS ok via ${USED_NS} (Original gesichert: /etc/resolv.conf.rufblocker-orig)."
  else
    echo "${LOG_TAG} WARNUNG: kein Nameserver aufloesbar - apt koennte scheitern. Restauriere Original."
    cp /etc/resolv.conf.rufblocker-orig /etc/resolv.conf 2>/dev/null || true
  fi
fi
chmod 0644 /etc/resolv.conf /etc/hosts /etc/nsswitch.conf 2>/dev/null || true

# ---------- apt-Sandbox (_apt): Selbsttest, im Notfall als root ------------------
# apt's http-Methode laeuft als _apt - kann dieser die Resolver-Dateien nicht
# lesen, meldet apt 'Temporary failure resolving', obwohl getent (root) geht.
APT_OPTS=(-o Acquire::Retries=3)
if command -v runuser >/dev/null 2>&1 && id _apt >/dev/null 2>&1; then
  if ! runuser -u _apt -- getent hosts deb.debian.org >/dev/null 2>&1; then
    echo "${LOG_TAG} apt-Sandbox (_apt) kann nicht aufloesen - korrigiere Dateirechte ..."
    chmod 0644 /etc/resolv.conf /etc/hosts /etc/nsswitch.conf 2>/dev/null || true
    if runuser -u _apt -- getent hosts deb.debian.org >/dev/null 2>&1; then
      echo "${LOG_TAG} _apt loest jetzt (Rechte korrigiert)."
    else
      echo "${LOG_TAG} _apt weiterhin tot - apt-Methoden laufen als root (APT::Sandbox::User=root)."
      APT_OPTS+=(-o APT::Sandbox::User=root)
    fi
  fi
fi

# ---------- apt: update + Pakete (3 Versuche, Endversuch sichtbar) ---------------
PKGS="python3 python3-pip python3-venv git curl ca-certificates nodejs npm"
echo "${LOG_TAG} >>> apt-get update ..."
APT_OK=0
for attempt in 1 2 3; do
  if timeout 300 apt-get update -qq "${APT_OPTS[@]}"; then APT_OK=1; break; fi
  echo "${LOG_TAG} apt-get update Versuch ${attempt} fehlgeschlagen - wiederhole in 10 s ..."
  sleep 10
done
if [ "${APT_OK}" != "1" ]; then
  echo "${LOG_TAG} apt-get update endgueltig fehlgeschlagen - sichtbarer Testlauf (echter Fehler):"
  timeout 120 apt-get update || true
  exit 1
fi

echo "${LOG_TAG} >>> apt: installiere Pakete (${PKGS}) ..."
APT_OK=0
for attempt in 1 2 3; do
  if timeout 900 apt-get install -y -qq "${APT_OPTS[@]}" --no-install-recommends ${PKGS}; then APT_OK=1; break; fi
  echo "${LOG_TAG} apt-get install Versuch ${attempt} fehlgeschlagen - wiederhole mit --fix-missing ..."
  timeout 300 apt-get update -qq "${APT_OPTS[@]}" >/dev/null 2>&1 || true
  apt-get install -y -qq --fix-missing >/dev/null 2>&1 || true
  sleep 5
done
if [ "${APT_OK}" != "1" ]; then
  echo "${LOG_TAG} apt-get install endgueltig fehlgeschlagen - sichtbarer Testlauf (echter Fehler):"
  timeout 300 apt-get install -y "${APT_OPTS[@]}" --no-install-recommends ${PKGS} || true
  exit 1
fi
if ! command -v node >/dev/null 2>&1 && ! command -v nodejs >/dev/null 2>&1; then
  echo "${LOG_TAG} FEHLER: nodejs trotz apt nicht vorhanden (PATH/Paketliste pruefen)."
  exit 1
fi

# ---------- venv + fastapi/uvicorn ------------------------------------------------
echo "${LOG_TAG} >>> pip: venv + fastapi/uvicorn ..."
python3 -m venv "/opt/${APP_NAME}-venv"
timeout 300 "/opt/${APP_NAME}-venv/bin/pip" install --quiet --upgrade pip
timeout 300 "/opt/${APP_NAME}-venv/bin/pip" install --quiet fastapi 'uvicorn[standard]'

# ---------- App holen --------------------------------------------------------------
echo "${LOG_TAG} >>> git clone RufBlocker ..."
if [ ! -d "/opt/${APP_NAME}/.git" ]; then
  timeout 300 git clone --depth 1 -b "${REPO_BRANCH}" "${REPO_URL}" "/opt/${APP_NAME}"
else
  echo "${LOG_TAG} App-Checkout vorhanden - ueberspringe clone."
fi
cd "/opt/${APP_NAME}"

# ---------- UI bauen ----------------------------------------------------------------
echo "${LOG_TAG} >>> Baue React-UI (npm install, kann einige Minuten dauern) ..."
if ! (
  cd ui \
    && timeout 900 npm install --no-audit --no-fund >/dev/null 2>&1 \
    && npm run build \
    && echo "${LOG_TAG} UI gebaut."
); then
  echo "${LOG_TAG} WARNUNG: UI-Build fehlgeschlagen (RAM/Netz?) - Backend/API laeuft trotzdem (Fallback-Seite)."
fi

# ---------- Service ------------------------------------------------------------------
echo "${LOG_TAG} >>> Installiere Service ..."
mkdir -p "/etc/${APP_NAME}" "/var/lib/${APP_NAME}"
[ -f "/etc/${APP_NAME}/sources.txt" ] || cp deploy/sources.example.txt "/etc/${APP_NAME}/sources.txt"
[ -f "/etc/${APP_NAME}/boxes.json" ] || cp deploy/boxes.example.json "/etc/${APP_NAME}/boxes.json"
sed -i "s|^ExecStart=.*|ExecStart=/opt/${APP_NAME}-venv/bin/python -m uvicorn main:app --host 0.0.0.0 --port ${WEB_PORT}|" "deploy/${APP_NAME}.service"
sed -i "s|^Environment=PORT=.*|Environment=PORT=${WEB_PORT}|" "deploy/${APP_NAME}.service"
sed -i "s|^WorkingDirectory=.*|WorkingDirectory=/opt/${APP_NAME}/app|" "deploy/${APP_NAME}.service"
cp "deploy/${APP_NAME}.service" "/etc/systemd/system/${APP_NAME}.service"
systemctl daemon-reload
systemctl enable "${APP_NAME}.service" >/dev/null
systemctl restart "${APP_NAME}.service"
echo "${LOG_TAG} FERTIG."
INNEREOF
  pct push "${CT_ID}" "${inner_file}" "/root/${APP_NAME}-inner.sh" --perms 0700
  rm -f "${inner_file}"
  msg_info "Führe Installation im CT aus (Log: /var/log/${APP_NAME}-setup.log) …"
  if ! pct exec "${CT_ID}" -- bash -c "set -o pipefail; env APP_NAME='${APP_NAME}' REPO_URL='${REPO_URL}' REPO_BRANCH='${REPO_BRANCH}' WEB_PORT='${WEB_PORT}' bash '/root/${APP_NAME}-inner.sh' 2>&1 | tee '/var/log/${APP_NAME}-setup.log'"; then
    msg_error "Installation im Container fehlgeschlagen – die letzten 60 Zeilen des Setup-Logs:"
    pct exec "${CT_ID}" -- tail -n 60 "/var/log/${APP_NAME}-setup.log" 2>/dev/null || true
    msg_error "Vollständiges Log im CT:  pct exec ${CT_ID} -- cat /var/log/${APP_NAME}-setup.log"
    return 1
  fi
  return 0
}

# ---------- Modi -----------------------------------------------------------------
do_status() {
  check_root; pve_check
  CT_ID=$(find_ct_id)
  echo -e "${GN}===== RufBlocker Status (CT ${CT_ID}) =====${CL}"
  local st ip svc api
  st=$(pct status "${CT_ID}" 2>&1 || true)
  if [[ "${st}" == *"running"* ]]; then
    ip=$(get_ct_ip)
    svc=$(pct exec "${CT_ID}" -- systemctl is-active "${APP_NAME}" 2>/dev/null || echo "unbekannt")
    echo " Service: ${svc}"
    echo " IP:      ${ip}"
    if [ -n "${ip}" ]; then
      echo " Web-UI:  http://${ip}:${WEB_PORT}"
      api=$(pct exec "${CT_ID}" -- curl -fsS "http://localhost:${WEB_PORT}/api/status" 2>/dev/null | head -c 200 || true)
      if [ -n "${api}" ]; then echo " Status:  ${api}"; fi
    fi
  else
    echo " CT ist gestoppt. Start:  pct start ${CT_ID}"
  fi
}
do_uninstall() {
  check_root; pve_check
  CT_ID=$(find_ct_id)
  msg_info "Deinstalliere RufBlocker im CT ${CT_ID} (im Terminal beantworten: j = Daten behalten, d = alles loeschen) …"
  ensure_ct_running
  if pct exec "${CT_ID}" -- test -f "/opt/${APP_NAME}/scripts/uninstall.sh" >/dev/null 2>&1; then
    pct exec "${CT_ID}" -- bash "/opt/${APP_NAME}/scripts/uninstall.sh" \
      || { msg_error "Deinstallation fehlgeschlagen (s.o.)."; exit 1; }
    msg_ok "RufBlocker deinstalliert. LXC selbst entfernen mit:  pct stop ${CT_ID} && pct destroy ${CT_ID}"
  else
    msg_error "uninstall.sh nicht im CT gefunden. Manuelles Aufräumen:  pct enter ${CT_ID}  →  rm -rf /opt/${APP_NAME}"
    exit 1
  fi
}
main_install() {
  header_info
  echo -e "${GN} RufBlocker Installer ${SCRIPT_VERSION} ${CL}\n"
  check_root; pve_check
  ARCH="$(host_arch)"
  next_ct_id
  find_template
  STORAGE=$(select_storage)
  msg_ok "Storage (Thin-Pool bevorzugt): ${STORAGE}"

  # ---------- Existierenden Container erkennen (Update / Repair) -----------------
  if pct status "${CT_ID}" >/dev/null 2>&1; then
    msg_info "CT ${CT_ID} existiert bereits – prüfe Installationsstand …"
    ensure_ct_running
    if pct exec "${CT_ID}" -- test -d "/opt/${APP_NAME}/.git" >/dev/null 2>&1; then
      msg_info "App installiert – aktualisiere nur die App im Container …"
      if ! pct exec "${CT_ID}" -- bash -c "REPO_URL='${REPO_URL}' REPO_BRANCH='${REPO_BRANCH}' bash /opt/${APP_NAME}/scripts/update.sh"; then
        msg_error "Update im Container fehlgeschlagen (s.o.)."
        exit 1
      fi
    else
      msg_info "App im CT nicht (vollständig) installiert – führe Installation aus (Repair) …"
      if ! wait_ct_network; then exit 1; fi
      if ! install_app_in_ct; then exit 1; fi
    fi
    if ! pct exec "${CT_ID}" -- systemctl is-active "${APP_NAME}" >/dev/null; then
      msg_error "Service nicht aktiv. Logs:  pct exec ${CT_ID} -- journalctl -u ${APP_NAME} -n 50 --no-pager"
      exit 1
    fi
    CT_IP=$(get_ct_ip)
    msg_ok "RufBlocker bereit: http://${CT_IP}:${WEB_PORT}"
    trap - ERR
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
  verify_ct_started

  msg_info "Warte auf Netzwerk im Container …"
  if ! wait_ct_network; then exit 1; fi
  CT_IP=$(get_ct_ip)
  if [ -z "${CT_IP}" ]; then
    msg_error "Keine IP vom CT erhalten."
    exit 1
  fi
  msg_ok "Container ${APP_NAME} läuft, IP: ${CT_IP}"

  if ! install_app_in_ct; then exit 1; fi

  # ---------- Verifikation --------------------------------------------------------
  msg_info "Verifikation: Service-Status …"
  sleep 5
  if ! pct exec "${CT_ID}" -- systemctl is-active "${APP_NAME}" >/dev/null; then
    msg_error "Service nicht aktiv:"
    pct exec "${CT_ID}" -- journalctl -u "${APP_NAME}" -n 100 --no-pager || true
    exit 1
  fi
  msg_ok "Service aktiv (systemctl is-active)."

  msg_info "Verifikation: HTTP-Check auf localhost:${WEB_PORT} …"
  local http_ok=0
  for _ in $(seq 1 15); do
    if pct exec "${CT_ID}" -- curl -fsS "http://localhost:${WEB_PORT}/api/status" >/dev/null 2>&1; then http_ok=1; break; fi
    sleep 2
  done
  if [ "${http_ok}" -ne 1 ]; then
    msg_error "Web-UI antwortet nicht. Logs:"
    pct exec "${CT_ID}" -- journalctl -u "${APP_NAME}" -n 100 --no-pager || true
    exit 1
  fi
  HTTP=$(pct exec "${CT_ID}" -- curl -fsS "http://localhost:${WEB_PORT}/api/status" 2>&1 || true)
  msg_ok "HTTP-Check erfolgreich: $(echo "${HTTP}" | head -c 120) …"

  msg_info "Verifikation: Erster Blocklist-Sync …"
  pct exec "${CT_ID}" -- curl -fsS -X POST "http://localhost:${WEB_PORT}/api/refresh" >/dev/null \
    || msg_warn "Erster Sync fehlgeschlagen (Netz? Quellen erreichbar?). Details: UI → Quell-Fehler."

  # ---------- Fertig --------------------------------------------------------------
  trap - ERR
  header_info
  echo -e "${GN}============================================================${CL}
 RufBlocker ist bereit! 🛡️

 Web-UI:        ${YW}http://${CT_IP}:${WEB_PORT}${CL}
 Blockliste:    ${YW}http://${CT_IP}:${WEB_PORT}/blocklist.txt${CL}
 Telefonbuch-XML: ${YW}http://${CT_IP}:${WEB_PORT}/blocklist.xml${CL}

 CT-ID:          ${CT_ID} (Name: ${APP_NAME}, onboot=1, Storage: ${STORAGE})
 Root-Passwort:  ${CT_PASSWORD}

 Verwaltung:     Installer erneut aufrufen mit --status bzw. --uninstall
                 (Update läuft automatisch, wenn der CT schon existiert)

 Nächste Schritte im LXC:
   - /etc/${APP_NAME}/boxes.json      → FRITZ!Box-Zugangsdaten eintragen
   - /etc/${APP_NAME}/sources.txt     → eigene Quellen (optional)
   - dann:  pct exec ${CT_ID} -- curl -X POST http://localhost:${WEB_PORT}/api/refresh

 FRITZ!Box: Telefonie → Telefonbuch → RufBlocker-Einträge als Rufsperre nutzen,
 oder die XML-URL als Online-Telefonbuch abonnieren.
${GN}============================================================${CL}"
}

# ---------- Dispatch -------------------------------------------------------------
parse_args "$@"
case "${MODE}" in
  install)   main_install ;;
  status)    do_status ;;
  uninstall) do_uninstall ;;
esac
