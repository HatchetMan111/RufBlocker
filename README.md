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

RufBlocker funktioniert **ohne jede Konfiguration** – es kommen fünf live verifizierte Quellen mit (jede URL geprüft, Stand 2026-11-30):

| Quelle | Umfang | Pflege | Format |
|---|---|---|---|
| [CallShield](https://github.com/SysAdminDoc/CallShield) – `data/spam_numbers.txt` | ~51.500 | ✅ wöchentlich (US FCC/FTC + Community, MIT) | TXT (E.164) |
| [FTC-Beschwerden](https://github.com/usacallerlookup/ftc-robocall-dataset) – `ftc-complaints-top-5000.csv` | ~5.000 | ✅ Stand 2026-09 (US-Regierungsdaten) | CSV |
| [SpamCalllist](https://github.com/dontobi/SpamCalllist) (archiviert) | ~370 | ⚠️ Stand 2024, MIT | FRITZ!Box-XML |
| [telefon-spam](https://github.com/hvoigt/telefon-spam) | ~370 | ⚠️ Stand 2020 | FRITZ!Box-XML |
| [OpenBlockBG](https://github.com/thebalkanfella/openblockbg) | ~30 | ✅ gepflegt (Bulgarien, Community) | TXT |

Die Engine erkennt die Formate automatisch – **Textliste** (eine Nummer pro Zeile), **CSV** („Name;Nummer" bzw. Fremd-CSVs wie das FTC-Format; Datums-/Zählspalten werden nicht als Nummern erkannt), **FRITZ!Box-Telefonbuch-XML** und **vCard** – und dedupliziert über alle Quellen: aktuell **~57.300 einzigartige Nummern**.

**PhoneBlock** ([phoneblock.net](https://phoneblock.net), 11.000+ Nummern, täglich gepflegt) ist die beste deutsche Quelle – und **jetzt direkt in RufBlocker integrierbar**:

> **„Warum gibt es keine weiteren deutschen Listen?“** – Kurze Antwort: Es gibt keine. Weder frei noch kaufbar. Geprüft (2026-11-30): **tellows** verkauft mit „PRO ab 1 €/Monat“ nur Werbefreiheit, **keine Liste**; die tellows-API ist ein B2B-Partnerprogramm (Einzelabfrage pro Nummer, für Telefonanlagen/Apps). **Telekom** und **Bundesnetzagentur** veröffentlichen keine Nummernlisten (DSGVO). Auf GitHub existieren nur die bereits eingebauten (archivierten) deutschen Listen. Internationale Listen (CallShield, FTC, OpenBlockBG) enthalten deutsche +49-Nummern mit. **Fazit: PhoneBlock ist die einzige kuratierte, aktuelle deutsche Quelle** – und die ist hier angebunden.

1. **Gratis-Konto** erstellen: [phoneblock.net](https://phoneblock.net) → „Registrieren“ → die **Willkommens-Mail** enthält Benutzername (UUID) und Passwort
2. In der **Web-UI** die Karte **„📇 PhoneBlock verbinden“** öffnen und **Benutzername (UUID) + Passwort** eintragen (oder einen Token, falls du einen aus deinem Konto hast) → **„Verbinden & synchronisieren“**
3. Fertig: RufBlocker lädt deine persönliche PhoneBlock-Liste **bei jedem Sync automatisch** mit (per Basic Auth bzw. Token, Zugang nur im Container unter `/etc/rufblocker/phoneblock.json`, nur root lesbar) und verteilt sie in **alle** Ausgaben (XML, TXT, vCard, CSV) und per TR-064 in alle Boxen.

> **Fehlermeldung „HTTP Error 404“** beim Verbinden: Das war ein Bug in RufBlocker (fehlender `/phoneblock`-Pfad im API-URL) und ist mit v1.4.2 behoben – Installer einfach erneut ausführen (Update-Pfad) und den Zugang neu eintragen. Ein **401** bedeutet dagegen „Benutzername/Passwort falsch“.

Status siehst du jederzeit in derselben Karte („Verbunden – letzter Import: N Nummern“) bzw. im API-Feld `phoneblock` von `/api/status`. Alternativ kann die FRITZ!Box die persönliche PhoneBlock-URL auch direkt abonnieren (*Anrufe → Rufsperrlisten → „Datei abonnieren“*) – das läuft dann ohne RufBlocker.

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

> **Schnellübersicht, was vollautomatisch geht:**
> ✅ FRITZ!Box (TR-064 / XML-Abo) · ✅ Asterisk/FreePBX/3CX (AGI/Dialplan) · ⚠️ UniFi Talk, Speedport, Provider-Boxen (nur manuell) · 📱 Handys/DECT (vCard/Call-Blocker-App)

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

**Ehrliche Information:** Speedport-Router (Hybrid, Smart, Plus, Pro, Lumava …) und die meisten anderen Provider-Boxen (z. B. Vodafone TG/AR, MagentaZuhause-Geräte) unterstützen **weder Online-Blocklisten noch Telefonbuch-Importe noch offenen TR-064-Zugriff**. Das ist eine Firmware-Einschränkung, die kein Skript umgehen kann – **auch RufBlocker nicht**. Es gibt keinen Weg, die Speedport-Firmware dazu zu bringen, eine Liste zu laden. Wer dir etwas anderes verspricht, verkauft dir kein funktionierendes Speedport-Feature.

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

**2. vCard aufs Handy (praktischste Lösung)**
`http://<LXC-IP>:8181/blocklist.vcf` auf dem Smartphone öffnen → Kontakte importieren (iOS: „Alle Kontakte hinzufügen"; Android: über die Kontakte-App). Die Nummern landen als „Spam …" im Telefonbuch – Anrufe erkennst du sofort.

**3. Call-Blocker-App (aktualisiert sich selbst)**
Die App lädt die Liste von RufBlocker und hält sie aktuell:
- Android: z. B. „Should I Answer" oder „Call Blocker" – JSON/TXT-URL von RufBlocker eintragen
- iOS: „Silence Unknown Callers" aktivieren (*Telefon → Stummschaltung unbekannter Anrufer*) – importierte Spam-Kontakte stören dann nicht mehr

**4. FRITZ!Box / IP-Telefonanlage hinter den Speedport (die einzige vollautomatische Lösung)**
Speedport bleibt Modem, die FRITZ!Box hängt dahinter und übernimmt die Telefonie – dort läuft RufBlocker automatisch (TR-064-Push oder XML-Abo, ohne manuelles Abtippen). Gebrauchte FRITZ!Boxen sind günstig; alternativ FreePBX/Asterisk als VM.

> **Kurz:** Am Speedport selbst geht keine automatische Liste. Die realistischen Wege sind (a) Top-Liste manuell eintragen, (b) vCard + Call-Blocker-App am Handy, oder (c) FRITZ!Box/PBX dahinter.

### ✅ UniFi / Ubiquiti

**UniFi-Netzwerkgeräte (Cloud Gateway UDM/UXG, USG, Dream Router) sind Router/Firewalls – sie blockieren keine Telefonnummern.** Für Spam-Anrufe gibt es dort schlicht keine Funktion, weil kein Telefonie-Stack vorhanden ist (auch nicht per API/SSH nachrüstbar). Eine Blockliste „einzuspeisen" ist also nicht möglich – das ist keine Lücke in RufBlocker, sondern eine fehlende Funktion der Geräteklasse.

**Aber:** UniFi deckt die *Telefonie* über **UniFi Talk** ab (eigene Cloud-Telefonanlage). Dort gibt es **Call Blocking** unter *Settings → Call Settings → Call Blocking* – allerdings **manuell gepflegt**, ohne Listen-Import oder API für externe Listen. RufBlocker kann UniFi Talk also nicht automatisch befüllen; praktikabel bleibt:

| Ziel | Weg |
|---|---|
| UniFi Talk | Call Blocking manuell – Nummern aus `/blocklist.top.csv` (die wahrscheinlichsten Spam-Anrufer) eintragen |
| DECT-/SIP-Telefone am UniFi-Netz | vCard importieren oder Call-Blocker-App mit RufBlocker-URL |
| Vollautomatisch | FRITZ!Box/PBX (Asterisk/FreePBX) hinter dem UniFi-Gateway – dort läuft RufBlocker per TR-064 bzw. AGI/Dialplan |

> **Kurz:** UniFi = Netzwerk, nicht Telefonie. Vollautomatik gibt es nur mit FRITZ!Box/PBX dahinter; UniFi Talk nimmt die Top-Liste manuell.

### 🌐 Weitere Router, Anlagen & Systeme

| Gerät/System | So geht's |
|---|---|
| **FRITZ!Box** | ✅ vollautomatisch: TR-064-Push (Variante A) oder XML-Online-Telefonbuch (Variante B) |
| **UniFi Talk** | manuell: *Settings → Call Settings → Call Blocking*, Nummern aus `/blocklist.top.csv` |
| **OpenWrt** (mit VoIP/LuCI) | `/blocklist.txt` oder `/blocklist.json` per Skript (cron) in eigene Sperrmechanismen laden |
| **Asterisk / FreePBX / Kamailio / 3CX** | `/blocklist.txt` per AGI/Dialplan-Skript abrufen – **vollautomatisch** (Blacklist-Context) |
| **Grandstream / Yealink / Snom** | vCard-Spam-Kontakte importieren, oder Blacklist per Provisioning-URL (XML/CSV) |
| **Nextcloud** | `/blocklist.vcf` als Adressbuch-Import, danach CardDAV-Sync auf alle Geräte |
| **FRITZ!Fon, Tablets, Handys der Familie** | gleiche vCard-Datei auf allen Geräten importieren |
| **Speedport / Vodafone / Magenta & Co.** | nur manuell (Top-Liste) oder vCard – siehe oben |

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
