#!/usr/bin/env bash
# RufBlocker Update (im Container ausführen): aktualisiert Code + UI + Service
set -euo pipefail
REPO_URL="${REPO_URL:-https://github.com/HatchetMan111/RufBlocker.git}"
APP_DIR="/opt/rufblocker"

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

# UI neu bauen (falls Node vorhanden), sonst statisches dist nutzen
if command -v npm >/dev/null 2>&1 && [ -d ui ]; then
  echo ">>> Baue React-UI …"
  (cd ui && npm install --no-audit --no-fund && npm run build) \
    || echo ">>> WARNUNG: UI-Build fehlgeschlagen - nutze vorhandene statische UI."
fi

echo ">>> Aktiviere Service neu …"
cp deploy/rufblocker.service /etc/systemd/system/rufblocker.service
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
