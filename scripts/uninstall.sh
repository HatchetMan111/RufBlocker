#!/usr/bin/env bash
# RufBlocker Deinstallation (im Container ausführen)
set -euo pipefail
read -rp "RufBlocker wirklich deinstallieren? Daten (/var/lib/rufblocker) behalten? [j/N/d] " answer
case "${answer:-N}" in
  j|J) keepdata=1 ;;
  d|D) keepdata=0 ;;
  *) echo "Abgebrochen."; exit 0 ;;
esac
systemctl disable --now rufblocker.service 2>&1 || true
rm -f /etc/systemd/system/rufblocker.service
systemctl daemon-reload
rm -rf /opt/rufblocker
rm -f /etc/rufblocker/sources.txt /etc/rufblocker/boxes.json
if [ "${keepdata}" = "0" ]; then rm -rf /var/lib/rufblocker /etc/rufblocker; fi
echo "RufBlocker deinstalliert."
echo "Hinweis: Den LXC selbst entfernen mit: pct stop <CTID> && pct destroy <CTID>"
