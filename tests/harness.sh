#!/usr/bin/env bash
# ============================================================================
# Mock-Harness fuer install/rufblocker.sh - kein Proxmox-Host noetig.
#
# Laeuft ohne Root: `unshare -rm` mappt den User auf EUID=0 (Root-Check des
# Installers greift). Alle PVE-Binaeries (pct/pveam/pvesh/pveversion/getent)
# werden ueber ein Mock-Verzeichnis ersetzt, python3 bleibt echt.
#
#   tests/harness.sh            alle Cases
#   tests/harness.sh 5          nur Case 5
#   tests/harness.sh 5,7,9      mehrere Cases
# ============================================================================
set -u
unset -f grep 2>/dev/null || true
MK="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$MK/../install/rufblocker.sh"
MOCKBIN="$MK/mocks/bin"
ST="$(mktemp -d)"
# HARNESS_KEEP=1 haelt das State-Verzeichnis fuer Debugging (Pfad wird ausgegeben)
if [ "${HARNESS_KEEP:-0}" = "1" ]; then
  trap - EXIT
else
  trap 'rm -rf "$ST"' EXIT
fi
PASS=0; FAIL=0

# ---------- Fixtures / Levers -------------------------------------------------
reset_case() {
  rm -f "$ST"/fx_* "$ST"/lever_* "$ST"/out "$ST"/rc "$ST"/calls.log "$ST"/ct_exists "$ST"/app_installed 2>/dev/null || true
  cat > "$ST/fx_pveam_available" <<'EOF'
system          debian-11-standard_11.7-1_amd64.tar.zst
system          debian-12-standard_12.12-1_amd64.tar.zst
system          debian-12-standard_12.12-1_arm64.tar.zst
system          debian-13-standard_13.2-1_amd64.tar.zst
EOF
  printf '[{"storage":"local","type":"dir","content":"iso,vztmpl,rootdir,images"},{"storage":"local-lvm","type":"lvmthin","content":"rootdir,images"}]' \
    > "$ST/fx_storage.json"
  echo 109 > "$ST/fx_ct_id"
  ENV_EXTRA=""
}
lever()        { touch "$ST/lever_$1"; }
seed_ct()      { touch "$ST/ct_exists"; }
seed_local_list() { cat > "$ST/fx_pveam_local_list"; }

# ---------- Runner -------------------------------------------------------------
run_installer() {
  # shellcheck disable=SC2086  # ENV_EXTRA enthaelt VAR=WERT-Zuweisungen ohne Leerzeichen
  ( unshare -rm env -i PATH="$MOCKBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      MOCK_STATE="$ST" TERM=xterm HOME=/root ${ENV_EXTRA} bash "$SCRIPT" "$@" ) > "$ST/out" 2>&1
  echo $? > "$ST/rc"
}
run_installer_body() {
  # wie der echte Einzeiler: bash -c "<script-text>" [args...]  ($0-Fallback-Grube)
  local script_text
  script_text=$(cat "$SCRIPT")
  # shellcheck disable=SC2086
  ( unshare -rm env -i PATH="$MOCKBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      MOCK_STATE="$ST" TERM=xterm HOME=/root ${ENV_EXTRA} bash -c "$script_text" "$@" ) > "$ST/out" 2>&1
  echo $? > "$ST/rc"
}

# ---------- Assertions ----------------------------------------------------------
t_pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
t_fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

assert_rc() {
  if [ "$(cat "$ST/rc")" -eq "$1" ]; then t_pass "Exit-Code $1"; else t_fail "Exit-Code erwartet $1, ist $(cat "$ST/rc")"; fi
}
assert_has() {
  if grep -qF -- "$1" "$ST/out" 2>/dev/null; then t_pass "Output: '$1'"; else t_fail "Output enthaelt NICHT: '$1'"; fi
}
assert_not_has() {
  if grep -qF -- "$1" "$ST/out" 2>/dev/null; then t_fail "Output enthaelt unerwartet: '$1'"; else t_pass "Output ohne: '$1'"; fi
}
assert_calls() {
  if [ -f "$ST/calls.log" ] && grep -qF -- "$1" "$ST/calls.log"; then t_pass "Call: '$1'"; else t_fail "Call fehlt: '$1'"; fi
}
assert_no_calls() {
  if [ -f "$ST/calls.log" ] && grep -qF -- "$1" "$ST/calls.log"; then t_fail "Unerwarteter Call: '$1'"; else t_pass "Kein Call: '$1'"; fi
}
assert_err_line_gt1() {
  # Der ERR-Trap muss eine echte Zeilennummer melden (Regression: 'Zeile 1')
  local n
  n=$(grep -oE 'Zeile [0-9]+' "$ST/out" 2>/dev/null | head -1 | grep -oE '[0-9]+' || true)
  if [ -n "$n" ] && [ "$n" -gt 1 ]; then t_pass "ERR-Trap meldet echte Zeile ($n)"; else t_fail "ERR-Trap-Zeile unbrauchbar: '$n' (Erwartung >1)"; fi
}

# ---------- Cases -----------------------------------------------------------------
case_1() { echo "Case 1: Fresh-Install amd64 (Happy Path, Download vom Index)"
  reset_case
  run_installer
  assert_rc 0
  assert_has "RufBlocker ist bereit"
  assert_has "Template: local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
  # v1.3.2-Regression: Download nur mit NACKTEM Namen (ohne vztmpl/-Praefix)
  assert_calls "pveam download local debian-12-standard_12.12-1_amd64.tar.zst"
  assert_no_calls "pveam download local vztmpl/"
  assert_calls "pct create 109 local:vztmpl/"
  assert_has "Storage (Thin-Pool bevorzugt): local-lvm"
  assert_has "Root-Passwort:"
  assert_not_has "FEHLER"
}
case_2() { echo "Case 2: Lokal liegen arm64 UND amd64 -> amd64 gewaehlt, kein Download"
  reset_case
  seed_local_list <<'EOF'
local:vztmpl/debian-12-standard_12.12-1_arm64.tar.zst  150.00MiB
local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst  149.00MiB
EOF
  run_installer
  assert_rc 0
  assert_has "Template (lokal gefunden): local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
  assert_no_calls "pveam download"
}
case_3() { echo "Case 3: Index hat nur arm64 -> klarer Abbruch mit Architektur-Hinweis"
  reset_case
  cat > "$ST/fx_pveam_available" <<'EOF'
system          debian-12-standard_12.12-1_arm64.tar.zst
system          debian-13-standard_13.2-1_arm64.tar.zst
EOF
  run_installer
  assert_rc 1
  assert_has "Kein Debian-Template fuer Architektur 'amd64'"
  assert_no_calls "pveam download"
}
case_4() { echo "Case 4: Debian-12-Download fehlschlag -> Fallback auf Debian-13"
  reset_case
  lever pveam_download_fail_12
  run_installer
  assert_rc 0
  assert_calls "pveam download local debian-12-standard_12.12-1_amd64.tar.zst"
  assert_calls "pveam download local debian-13-standard_13.2-1_amd64.tar.zst"
  assert_has "Template: local:vztmpl/debian-13-standard_13.2-1_amd64.tar.zst"
}
case_5() { echo "Case 5: Download schlaegt total fehl -> echter Fehler + Diagnose sichtbar"
  reset_case
  lever pveam_download_fails
  run_installer
  assert_rc 1
  assert_has "Template-Download fehlgeschlagen"
  assert_has "mock: download error (netz)"
  assert_has "DNS ok - download.proxmox.com ist aufoesbar."
  assert_has "Haeufige Ursachen"
}
case_6() { echo "Case 6: pct create fehlschlag -> ERR-Trap mit echter Zeilennummer + Datei-Debug-Hinweis"
  reset_case
  lever pct_create_fails
  run_installer
  assert_rc 1
  assert_has "FEHLER (Exit 1, Zeile"
  assert_err_line_gt1
  assert_has "rufblocker-debug.sh"
}
case_7() { echo "Case 7: pveam update fehlschlag -> Warnung, Cache-Liste wird trotzdem genutzt"
  reset_case
  lever pveam_update_fails
  run_installer
  assert_rc 0
  assert_has "'pveam update' meldete einen Fehler"
  assert_has "Template: local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst"
}
case_8() { echo "Case 8: CT existiert bereits mit App -> Update-Pfad statt Neuinstallation"
  reset_case
  seed_ct
  touch "$ST/app_installed"
  run_installer
  assert_rc 0
  assert_has "existiert bereits"
  assert_calls "bash /opt/rufblocker/scripts/update.sh"
  assert_no_calls "pct create"
}
case_9() { echo "Case 9: Update im CT fehlschlag -> klare Meldung, Exit 1"
  reset_case
  seed_ct
  touch "$ST/app_installed"
  lever update_fails
  run_installer
  assert_rc 1
  assert_has "Update im Container fehlgeschlagen"
}
case_10() { echo "Case 10: CT-Start scheitert still (pct create Exit 0) -> verify_ct_started bricht ab"
  reset_case
  lever fail_spawn
  run_installer
  assert_rc 1
  assert_has "laeuft nicht nach pct create --start 1"
  assert_has "Architektur"
}
case_11() { echo "Case 11: Kein Netzwerk im CT -> harter Abbruch mit Diagnose"
  reset_case
  lever net_down
  run_installer
  assert_rc 1
  assert_has "kein Netzwerk"
}
case_12() { echo "Case 12: Web-UI antwortet nicht -> Verifikation schlaegt fehl, Logs angehaengt"
  reset_case
  lever http_down
  run_installer
  assert_rc 1
  assert_has "Web-UI antwortet nicht"
  assert_calls "journalctl"
}
case_13() { echo "Case 13: --status zeigt Service/IP/Web-UI"
  reset_case
  seed_ct
  run_installer --status
  assert_rc 0
  assert_has "RufBlocker Status (CT 109)"
  assert_has "Service: active"
  assert_has "Web-UI:  http://10.120.1.99:8181"
}
case_14() { echo "Case 14: --uninstall ruft uninstall.sh im CT auf"
  reset_case
  seed_ct
  run_installer --uninstall
  assert_rc 0
  assert_calls "bash /opt/rufblocker/scripts/uninstall.sh"
  assert_has "RufBlocker deinstalliert"
}
case_15() { echo "Case 15: --id 105 uebersteuert die automatische CT-Suche"
  reset_case
  seed_ct
  echo 105 > "$ST/fx_ct_id"
  run_installer --status --id 105
  assert_rc 0
  assert_calls "pct status 105"
}
case_16() { echo "Case 16: Einzeiler-Form 'bash -c <script> -- --status' (\$0-Fallback + '--'-Trenner)"
  reset_case
  seed_ct
  run_installer_body -- --status
  assert_rc 0
  assert_has "RufBlocker Status (CT 109)"
}
case_17() { echo "Case 17: Unbekannte Option -> Usage + Exit 1"
  reset_case
  run_installer --foo
  assert_rc 1
  assert_has "Unbekannte Option: '--foo'"
}
case_18() { echo "Case 18: --help zeigt Optionen ohne Installation"
  reset_case
  run_installer --help
  assert_rc 0
  assert_has "--uninstall"
  assert_no_calls "pct create"
}
case_19() { echo "Case 19: CT_TEMPLATE manuell gesetzt -> kein pveam, Template 1:1 genutzt"
  reset_case
  ENV_EXTRA="CT_TEMPLATE=local:vztmpl/debian-12-standard_12.7-1_amd64.tar.zst"
  run_installer
  assert_rc 0
  assert_has "Template (manuell): local:vztmpl/debian-12-standard_12.7-1_amd64.tar.zst"
  assert_no_calls "pveam download"
  assert_calls "pct create 109 local:vztmpl/debian-12-standard_12.7-1_amd64.tar.zst"
}
case_20() { echo "Case 20: CT existiert OHNE App (Halb-Install) -> Repair-Pfad mit Inner-Script"
  reset_case
  seed_ct
  run_installer
  assert_rc 0
  assert_has "führe Installation aus (Repair)"
  assert_calls "pct push"
  assert_calls "/root/rufblocker-inner.sh"
  assert_no_calls "update.sh"
  assert_has "RufBlocker bereit: http://10.120.1.99:8181"
}
case_21() { echo "Case 21: Inner-Install schlägt fehl -> Log-Tail sichtbar statt stiller FAIL"
  reset_case
  lever install_fails
  run_installer
  assert_rc 1
  assert_has "die letzten 60 Zeilen des Setup-Logs"
  assert_calls "tail -n 60"
  assert_has "cat /var/log/rufblocker-setup.log"
}

# ---------- Runner-Loop ------------------------------------------------------------
run_case() {
  case "$1" in
    1)  case_1 ;;
    2)  case_2 ;;
    3)  case_3 ;;
    4)  case_4 ;;
    5)  case_5 ;;
    6)  case_6 ;;
    7)  case_7 ;;
    8)  case_8 ;;
    9)  case_9 ;;
    10) case_10 ;;
    11) case_11 ;;
    12) case_12 ;;
    13) case_13 ;;
    14) case_14 ;;
    15) case_15 ;;
    16) case_16 ;;
    17) case_17 ;;
    18) case_18 ;;
    19) case_19 ;;
    20) case_20 ;;
    21) case_21 ;;
    *)  echo "Unbekannter Case: $1"; exit 2 ;;
  esac
}

if [ $# -gt 0 ]; then
  IFS=',' read -r -a WANTED <<< "$1"
else
  WANTED=(1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21)
fi
for w in "${WANTED[@]}"; do
  run_case "$w"
done

echo
echo "============================================================"
echo "Harness: ${PASS} Assertions PASS, ${FAIL} FAIL"
echo "============================================================"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi
