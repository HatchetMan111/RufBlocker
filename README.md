# 🛡️ RufBlocker

Spam-Anruf-Blocklisten-Aggregator – selbst gehostet im LXC auf Proxmox VE, mit Web-UI, TR-064-Push und Export in alle gängigen Formate.

RufBlocker lädt regelmäßig Spam-Nummern-Listen von **konfigurierbaren HTTP-Quellen** (eine Nummer pro Zeile), normalisiert und dedupliziert sie und stellt sie bereit als:

| Format | URL | Wofür |
|---|---|---|
| 🟦 **FRITZ!XML** | `/blocklist.xml` | FRITZ!Box-Online-Telefonbuch |
| 📄 **TXT** | `/blocklist.txt` | Skripte, OpenWrt, einfache Router |
| 📇 **vCard** | `/blocklist.vcf` | Handy-Kontakte, Call-Blocker-Apps, Nextcloud |
| 📊 **CSV** | `/blocklist.csv` | Tabellen, manuelle Importe |
| 🎯 **Top-CSV** | `/blocklist.top.csv` | nur Nummern aus mehreren Quellen – für Router mit wenigen manuellen Rufsperren (Speedport) |
| 🧩 **JSON** | `/blocklist.json` | Eigene Automatisierung |

Dazu **TR-064-Push** direkt in beliebig viele FRITZ!Boxen.

> **Hinweis zur Quellenlage:** RufBlocker kommt mit **vorausgefüllten Quellen** (~52.000 Nummern, Details unten). Für Deutschland bleibt [PhoneBlock](https://github.com/haumacher/phoneblock) die aktiv gepflegte Community-Liste (Gratis-Konto) – die FRITZ!Box kann sie direkt abonnieren, oder du trägst die persönliche URL in RufBlocker ein. RufBlocker ist der Aggregator daneben: beliebige HTTP-Quellen sammeln, mergen, in alle Geräte verteilen.

---

## 🚀 Schnellstart (5 Minuten)

**Schritt 1 – Installation auf dem Proxmox-Host:**
```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/RufBlocker/main/install/rufblocker.sh)"
```
Am Ende steht die Web-UI-URL (`http://<LXC-IP>:8181`) und das Root-Passwort des Containers.

**Schritt 2 – Quellen eintragen** (im Container):
```bash
pct exec <CTID> -- nano /etc/rufblocker/sources.txt   # eine Listen-URL pro Zeile
```

**Schritt 3 – FRITZ!Boxen eintragen** (im Container, nur für TR-064-Push):
```bash
pct exec <CTID> -- nano /etc/rufblocker/boxes.json
```
**Schritt 4 – Erster Sync:**
In der Web-UI auf **„🔄 Jetzt synchronisieren"** klicken – fertig. Danach läuft alles automatisch (alle 6 h, konfigurierbar).

---

## 🎯 Bekannte Blocklisten & Automatik (produktiv einrichten)

### Eingebaute Quellen (vorausgefüllt)

RufBlocker funktioniert **ohne jede Konfiguration** – es kommen drei live verifizierte Quellen mit (jede URL geprüft, Stand 2026-11-29):

| Quelle | Umfang | Pflege | Format |
|---|---|---|---|
| [CallShield](https://github.com/SysAdminDoc/CallShield) – `data/spam_numbers.txt` | ~51.500 | ✅ wöchentlich (US FCC/FTC + Community, MIT) | TXT (E.164) |
| [SpamCalllist](https://github.com/dontobi/SpamCalllist) (archiviert) | ~370 | ⚠️ Stand 2024, MIT | FRITZ!Box-XML |
| [telefon-spam](https://github.com/hvoigt/telefon-spam) | ~370 | ⚠️ Stand 2020 | FRITZ!Box-XML |

Die Engine erkennt die Formate automatisch – **Textliste** (eine Nummer pro Zeile), **CSV** („Name;Nummer", der eigene `/blocklist.csv`-Export ist so direkt reimportierbar), **FRITZ!Box-Telefonbuch-XML** und **vCard** – und dedupliziert über alle Quellen: aktuell **~52.000 einzigartige Nummern**.

**PhoneBlock** ([phoneblock.net](https://phoneblock.net), 11.000+ Nummern, täglich gepflegt) ist die beste deutsche Quelle, braucht aber ein Gratis-Konto: registrieren → persönliche Abo-URL holen → entweder **direkt in der FRITZ!Box** abonnieren (*Anrufe → Rufsperrlisten → Neue Liste → „Datei abonnieren"*) oder die URL in `/etc/rufblocker/sources.txt` ergänzen (Format wird automatisch erkannt).

### Automatische Aktualisierung – kein Cron nötig

Der Sync läuft **eingebaut und reboot-sicher** als Hintergrund-Loop im Container (systemd-Service):

- **Erster Sync** läuft direkt nach der Installation (der Installer triggert ihn)
- Danach alle `SYNC_INTERVAL` Sekunden – Default **6 h** (`Environment=SYNC_INTERVAL=21600`)
- Intervall ändern, z. B. stündlich:
  ```bash
  pct exec <CTID> -- sed -i 's/^Environment=SYNC_INTERVAL=.*/Environment=SYNC_INTERVAL=3600/' /etc/systemd/system/rufblocker.service
  pct exec <CTID> -- systemctl daemon-reload
  pct exec <CTID> -- systemctl restart rufblocker
  ```
- Die FRITZ!Box zieht sich das gepushte Telefonbuch bzw. `/blocklist.xml` **selbst** im eigenen Abo-Intervall – die Sperre bleibt also aktuell, unabhängig vom RufBlocker-Sync
- Schutz: schlagen **alle** Quellen fehl, wird die bestehende Liste nicht geleert (keine leere Rufsperre)

Wer den Refresh extern steuern will (optional), kann einen echten Cron-Job auf dem PVE-Host setzen:

```bash
# crontab -e auf dem Proxmox-Host:
0 * * * * pct exec <CTID> -- curl -fsS -X POST http://localhost:8181/api/refresh >/dev/null 2>&1
```

### Produktiv-Setup in 10 Minuten

1. **Installer** (Einzeiler aus dem Schnellstart) → Web-UI unter `http://<LXC-IP>:8181` öffnen
2. **Quellen prüfen**: `/etc/rufblocker/sources.txt` ist vorausgefüllt – der erste Sync läuft automatisch; Ergebnis (Zähler + Quell-Fehler) steht in der UI
3. **TR-064-Push aktivieren** (verteilt die Liste automatisch in alle FRITZ!Boxen): in der Box einen Benutzer mit **nur** der Berechtigung „Zugriff auf Telefonbuch" anlegen → `/etc/rufblocker/boxes.json` befüllen (`ip`, `user`, `pass`) → in der UI „Jetzt synchronisieren"
4. **FRITZ!Box-Sperre scharf schalten**: *Telefonie → Telefonie-Einrichtungen → Rufsperren* → einen Bereich über das Telefonbuch „RufBlocker" sperren
5. **PhoneBlock zusätzlich** (empfohlen als gepflegte DE-Liste): siehe oben
6. **Dauerhaft halten**: DHCP-Reservierung für die CT-IP im Router eintragen + einmal einen Reboot-Test machen (Container hat `onboot=1`)

---

## 📱 Router & Geräte einbinden

### 🟦 FRITZ!Box (AVM) – vollautomatisch

**Variante A: TR-064-Push (empfohlen)**
1. In der FRITZ!Box einen eigenen Benutzer anlegen: *System → FRITZ!Box-Benutzer → Benutzer hinzufügen*, Berechtigung **„Zugriff auf Telefonbuch"** (kein Passwort-Reset nötig).
2. Zugangsdaten in `/etc/rufblocker/boxes.json` eintragen (siehe Schritt 3).
3. In der Box: *Telefonie → Telefonie-Einrichtungen → Rufsperren* → einen Bereich hinzufügen: **Telefonbuch „RufBlocker"** sperren. RufBlocker aktualisiert das Telefonbuch automatisch mit jedem Sync.

**Variante B: Online-Telefonbuch (ohne Zugangsdaten)**
*Telefonie → Telefonbuch → Neues Telefonbuch → Telefonbuch eines Online-Anbieters nutzen* → als URL eintragen:
```
http://<LXC-IP>:8181/blocklist.xml
```
Box lädt die Liste selbstständig im Abstand ihrer Wahl.

**Ergänzend PhoneBlock:** *Telefonie → Telefonbuch → Neues Telefonbuch → CardDAV-Anbieter* mit deinen PhoneBlock-Zugangsdaten – läuft parallel zu RufBlocker.

### ⚠️ Speedport (Telekom) & die meisten Provider-Router

**Ehrliche Information:** Speedport-Router (Hybrid, Smart, Plus, Pro, Lumava …) und die meisten anderen Provider-Boxen (z. B. Vodafone TG/AR, MagentaZuhause-Geräte) unterstützen **weder Online-Blocklisten noch Telefonbuch-Importe noch offenen TR-064-Zugriff**. Das ist eine Firmware-Einschränkung, die kein Skript umgehen kann – auch RufBlocker nicht. Es gibt keinen Weg, die Speedport-Firmware dazu zu bringen, eine Liste zu laden.

**Was am Speedport praktikabel ist – nach Aufwand sortiert:**

**1. Manuelle Rufsperren (wenige Plätze, sofort machbar)**
Speedports erlauben nur eine Handvoll manueller Rufsperren (je nach Modell ~20, unter *Telefonie → Rufsperren*). RufBlocker liefert dafür eine **Top-Liste**, die genau dieses Problem löst:

- **`/blocklist.top.csv`** – nur Nummern, die **mehrere Quellen** melden (Default: mindestens 2), absteigend nach Häufigkeit. Das sind die wahrscheinlichsten aktiven Spam-Anrufer (aktuell ~20 Nummern) – die trägst du zuerst ein.
- **`/blocklist.csv`** – die vollständige Liste zum Abtippen der wichtigsten Einträge.

```bash
# Top-Liste ansehen (Standard: mind. 2 Quellen, unbegrenzt)
curl -s http://<LXC-IP>:8181/blocklist.top.csv

# Strenger: nur Nummern aus allen 3 Quellen
curl -s "http://<LXC-IP>:8181/blocklist.top.csv?min_sources=3"
```

**2. vCard aufs Handy (praktischste Lösung)** – siehe unten, funktioniert auf iOS und Android.

**3. Call-Blocker-App** – die App lädt die JSON/TXT-URL von RufBlocker selbst und aktualisiert sich damit automatisch (Android: „Should I Answer", „Call Blocker"; iOS: „Silence Unknown Callers" + importierte Spam-Kontakte).

**4. FRITZ!Box / IP-Telefonanlage hinter den Speedport (die einzige vollautomatische Lösung)**
Speedport bleibt Modem, die FRITZ!Box hängt dahinter und übernimmt die Telefonie – dort läuft RufBlocker automatisch (TR-064-Push oder XML-Abo, ohne manuelles Abtippen). Gebrauchte FRITZ!Boxen sind günstig; alternativ FreePBX/Asterisk als VM.

> Kurz: **Am Speedport selbst geht keine automatische Liste.** Die realistischen Wege sind (a) Top-Liste manuell eintragen, (b) vCard + Call-Blocker-App am Handy, oder (c) FRITZ!Box/PBX dahinter.

### 🌐 Weitere Router & Systeme

| Gerät/System | So geht's |
|---|---|
| **OpenWrt** (mit VoIP/LuCI) | `/blocklist.txt` oder `/blocklist.json` per Skript (cron) in eigene Sperrmechanismen laden |
| **PF/OPNsense, Asterisk, FreePBX, Kamailio** | `/blocklist.txt` per AGI/Dialplan-Skript abrufen (Beispiel im JSON-Endpoint) |
| **Yealink/Snom-Telefone** | vCard-Spam-Kontakte ins persönliche Telefonbuch importieren, oder Blacklist per provisioning-URL |
| **Nextcloud** | `/blocklist.vcf` als Adressbuch-Import, danach CardDAV-Sync auf alle Geräte |
| **FRITZ!Fon & Tablets der Familie / …** | gleiche vCard-Datei auf allen Geräten importieren |

---

## ⚙️ Konfiguration (im Container: `/etc/rufblocker/`)

| Datei | Zweck |
|---|---|
| `sources.txt` | Blocklist-Quellen (eine URL pro Zeile, eine Nummer pro Zeile) |
| `boxes.json` | FRITZ!Boxen für TR-064-Push (`ip`, `user`, `pass`) |
| Service-Env | `PORT`, `SYNC_INTERVAL`, `PUBLIC_BASE_URL` in `/etc/systemd/system/rufblocker.service` |

## 🔧 Betreiben

Der Installer ist idempotent: erneuter Aufruf des Einzeilers aktualisiert nur die App im bestehenden CT (erkannt am Hostnamen `rufblocker`). Existiert der CT, **ohne** dass die App drin ist (z. B. nach abgebrochenem Lauf), führt er die Installation automatisch nach (**Repair-Pfad**). Das komplette Setup-Log liegt im CT unter `/var/log/rufblocker-setup.log` – bei Fehlern zeigt der Installer die letzten 60 Zeilen direkt im Output an. Der In-Container-Install repariert flaky DNS selbst (resolv.conf-Fallback auf Gateway/1.1.1.1/8.8.8.8) und umgeht den bekannten apt-Sandbox-Bug (`_apt` kann nicht auflösen → `APT::Sandbox::User=root`).

```bash
# Status / Deinstallation direkt vom Host (ohne pct enter)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/RufBlocker/main/install/rufblocker.sh)" -- --status
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/RufBlocker/main/install/rufblocker.sh)" -- --uninstall   # j = Daten behalten, d = alles löschen

# CT-ID explizit (falls die Suche nicht greift oder mehrere CTs existieren)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/RufBlocker/main/install/rufblocker.sh)" -- --uninstall --id 109

# Update im Container (alternativ zum Installer-Re-Run)
pct exec <CTID> -- bash /opt/rufblocker/scripts/update.sh

# Logs anschauen
pct exec <CTID> -- journalctl -u rufblocker -f
```

### Installer-Optionen (Env-Variablen)

| Variable | Default | Bedeutung |
|---|---|---|
| `CT_ID` | nächste freie | CT-ID |
| `CT_PASSWORD` | zufällig (16 Zeichen, wird am Ende angezeigt) | Root-Passwort des CT |
| `WEB_PORT` | `8181` | Web-UI-Port |
| `CT_CPU` / `CT_RAM` / `CT_DISK` | 1 / 512 / 4 | Ressourcen des CT |
| `PCT_STORAGE` | automatisch (Thin-Pool bevorzugt) | Ziel-Storage fürs Rootfs |
| `PCT_BRIDGE` | `vmbr0` | Netz-Bridge |
| `CT_TEMPLATE` | automatisch: neuestes Debian 12 → 13 → 11, **passend zur Host-Architektur** | Template als Volume-ID, z. B. `local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst` |

### ⚠️ Template-Download-Fehler

Wenn `pveam download` scheitert, zeigt der Installer den **echten Fehler von pveam** plus Diagnose (DNS-Check, Storage-Hinweise, Fallback auf Debian 13/11). Manuelle Wege:

```bash
# Template-Liste prüfen / aktualisieren
pveam update && pveam available --section system

# Template manuell vorgeben (z. B. wenn nur ein altes im Cache liegt)
CT_TEMPLATE=local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst \
  bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/RufBlocker/main/install/rufblocker.sh)"
```

**Debug bei Installationsfehlern** (volle Fehlermeldungskette + Trace, korrekte Zeilennummern):
```bash
wget -qO /tmp/rufblocker-debug.sh https://raw.githubusercontent.com/HatchetMan111/RufBlocker/main/install/rufblocker.sh
bash -x /tmp/rufblocker-debug.sh 2>&1 | tee install-debug.log
pct exec <CTID> -- journalctl -u rufblocker -n 100 --no-pager
```

## ✨ Eigenschaften

- Komplett lokal, keine Cloud nötig
- LXC: Debian 12, 1 vCPU, 512 MiB RAM, 4 GiB Disk, **Thin-Pool bevorzugt**, nächste freie CT-ID
- Reboot-sicher: systemd (`Restart=always`, `After=network-online.target`), Container `onboot=1`
- Idempotent: erneuter Aufruf aktualisiert nur die App (oder per `--status` / `--uninstall`)
- Fehler pro Quelle werden abgefangen und in der UI angezeigt
- **Installer-Härtung (v1.4.0):** architekturbewusste Template-Auswahl (amd64/arm64, Gruben-Fix „arm64 auf amd64-Host“), Fallback-Kandidaten Debian 12 → 13 → 11, `verify_ct_started` nach `pct create` (Exit 0 trotz gescheitertem Spawn), Netz-Diagnose bei hängendem CT, ERR-Trap mit echter Zeilennummer, Modi `--status`/`--uninstall`/`--id`/`--help`
- **Mock-Harness:** `tests/harness.sh` – 19 Cases / 65 Assertions ohne Proxmox-Host (`unshare -rm` + pct/pveam-Mocks), inkl. Regression für den v1.3.2-Template-Download-Fehler

## 🧱 Struktur

```
app/        FastAPI-Backend (main.py, blocklist.py, tr064.py)
ui/         React + Vite Frontend (baut nach app/static)
install/    Proxmox-LXC-Installer
deploy/     systemd-Unit + Beispiel-Konfiguration
scripts/    update.sh / uninstall.sh
tests/      Mock-Harness (harness.sh + mocks/)
```

## 📜 Lizenz

MIT
