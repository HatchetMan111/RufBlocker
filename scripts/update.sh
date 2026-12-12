#!/usr/bin/env bash
# RufBlocker Update (im Container ausführen): aktualisiert Code + UI + Service
#
# WICHTIG: Die installierte Unit enthält Anpassungen aus dem Installer
# (venv-Python im ExecStart, gesetzter PORT, WorkingDirectory). Sie werden
# VOR dem Überschreiben ausgelesen und danach wieder in die neue Unit
# eingesetzt - sonst startet der Service nach dem Update mit System-Python
# (ohne fastapi) oder auf dem falschen Port.
set -euo pipefail
REPO_URL="${REPO_URL:-https://github.com/HatchetMan111/RufBlocker.git}"
APP_DIR="/opt/rufblocker"
UNIT="/etc/systemd/system/rufblocker.service"
VENV_PIP="/opt/rufblocker-venv/bin/pip"

echo ">>> RufBlocker Update von ${REPO_URL}"
if [ ! -d "${APP_DIR}/.git" ]; then
  echo "FEHLER: ${APP_DIR} ist kein Git-Checkout. Bitte neu installieren." >&2
  exit 1
fi
cd "${APP_DIR}"
git fetch --all 2>&1 || true
OLD=$(git rev-parse --short HEAD)
git pull --ff-only || { echo "FEHLER: git pull fehlgeschlagen (lokale Änderungen?). 'git stash' prüfen." >&2; exit 1; }
NEW=$(git rev-parse --short HEAD)
echo ">>> ${OLD} -> ${NEW}"

# Python-Pakete aus requirements.txt aktualisieren (venv, falls vorhanden)
if [ -x "${VENV_PIP}" ] && [ -f app/requirements.txt ]; then
  echo ">>> Aktualisiere Python-Pakete (venv) …"
  timeout 600 "${VENV_PIP}" install --quiet -r app/requirements.txt \
    || echo ">>> WARNUNG: pip-Update fehlgeschlagen - weiter mit den alten Paketen."
fi

# UI neu bauen (falls Node vorhanden), sonst statisches dist nutzen
if command -v npm >/dev/null 2>&1 && [ -d ui ]; then
  echo ">>> Baue React-UI …"
  (cd ui && npm install --no-audit --no-fund && npm run build) \
    || echo ">>> WARNUNG: UI-Build fehlgeschlagen - nutze vorhandene statische UI."
fi

echo ">>> Aktiviere Service neu …"
# Anpassungen der installierten Unit sichern (ExecStart, PORT, WorkingDirectory)
OLD_EXEC=""; OLD_PORT=""; OLD_WD=""
if [ -f "${UNIT}" ]; then
  OLD_EXEC=$(grep -oP '^ExecStart=\K.*' "${UNIT}" || true)
  OLD_PORT=$(grep -oP '^Environment=PORT=\K[0-9]+' "${UNIT}" || true)
  OLD_WD=$(grep -oP '^WorkingDirectory=\K.*' "${UNIT}" || true)
fi
cp deploy/rufblocker.service "${UNIT}"
[ -n "${OLD_EXEC}" ] && sed -i "s|^ExecStart=.*|ExecStart=${OLD_EXEC}|" "${UNIT}" || true
[ -n "${OLD_PORT}" ] && sed -i "s|^Environment=PORT=.*|Environment=PORT=${OLD_PORT}|" "${UNIT}" || true
[ -n "${OLD_WD}" ] && sed -i "s|^WorkingDirectory=.*|WorkingDirectory=${OLD_WD}|" "${UNIT}" || true
systemctl daemon-reload
systemctl restart rufblocker.service

sleep 3
if systemctl is-active --quiet rufblocker.service; then
  echo ">>> Update OK, Service aktiv."
else
  echo "FEHLER: Service startet nicht. Logs:" >&2
  journalctl -u rufblocker -n 50 --no-pager >&2
  exit 1
fi
