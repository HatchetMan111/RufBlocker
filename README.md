# 🛡️ RufBlocker

Spam-Anruf-Blocklisten-Aggregator – selbst gehostet im LXC auf Proxmox VE, mit Web-UI, TR-064-Push und Export in alle gängigen Formate.

RufBlocker lädt regelmäßig Spam-Nummern-Listen von **konfigurierbaren HTTP-Quellen** (eine Nummer pro Zeile), normalisiert und dedupliziert sie und stellt sie bereit als:

| Format | URL | Wofür |
|---|---|---|
| 🟦 **FRITZ!XML** | `/blocklist.xml` | FRITZ!Box-Online-Telefonbuch |
| 📄 **TXT** | `/blocklist.txt` | Skripte, OpenWrt, einfache Router |
| 📇 **vCard** | `/blocklist.vcf` | Handy-Kontakte, Call-Blocker-Apps, Nextcloud |
| 📊 **CSV** | `/blocklist.csv` | Tabellen, manuelle Importe |
| 🧩 **JSON** | `/blocklist.json` | Eigene Automatisierung |

Dazu **TR-064-Push** direkt in beliebig viele FRITZ!Boxen.

> **Hinweis zur Quellenlage:** Es gibt aktuell keine öffentlich anonym abrufbare, gepflegte deutsche Spam-Anruf-Rohliste. Der etablierte Community-Dienst ist [PhoneBlock](https://github.com/haumacher/phoneblock) (CardDAV, Gratis-Konto) – den kann die FRITZ!Box direkt abonnieren. RufBlocker ist der Aggregator daneben: eigene Listen von beliebigen HTTP-Quellen sammeln, mergen, in alle Geräte verteilen.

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

**Ehrliche Information:** Speedport-Router (Hybrid, Smart, Plus, Pro, Lumava …) und die meisten anderen Provider-Boxen (z. B. Vodafone TG/AR, MagentaZuhause-Geräte) unterstützen **weder Online-Blocklisten noch Telefonbuch-Importe noch offenen TR-064-Zugriff**. Das ist eine Firmware-Einschränkung, die kein Skript umgehen kann. Deine Optionen:

1. **vCard auf das Handy** (praktischste Lösung): Öffne `http://<LXC-IP>:8181/blocklist.vcf` auf dem Smartphone → Kontakte importieren (iOS: „Alle Kontakte hinzufügen"; Android: über Kontakte-App importieren). Die Nummern landen als „Spam …" im Telefonbuch. Anrufe erkennst du sofort und ignorierst sie, oder du nutzt:
2. **Call-Blocker-App kombinieren:**
   - Android: z. B. „Should I Answer" oder „Call Blocker" – Filter für Nummern aus eigenen Kontakten/Kategorien, oder die App lädt selbst Blocklisten (JSON/TXT-URLs von RufBlocker nutzbar).
   - iOS: „Silence Unknown Callers" aktivieren (*Telefon → Stummschaltung unbekannter Anrufer*) – die importierten Spam-Kontakte stören dann nicht mehr.
3. **vorgeschaltete FRITZ!Box / PBX:** Wer weiterhin den Speedport als Modem nutzt, kann eine gebrauchte FRITZ!Box (oder eine IP-Telefonanlage wie eine Auerswald/FreePBX-VM) **hinter** den Speedport hängen und dort RufBlocker per Variante A/B einbinden.
4. **Am Speedport manuell (begrenzt):** Speedports erlauben nur wenige manuelle Rufsperren-Einträge (meist ≤ 20, je nach Modell unter *Telefonie → Rufsperren*). Die CSV-Liste aus der UI hilft zum Abtippen der wichtigsten Nummern – für hunderte Spam-Nummern ungeeignet.

> Kurz: **Am Speedport selbst geht keine automatische Liste.** Der praktikable Weg ist vCard + Call-Blocker-App am Handy oder eine FRITZ!Box/PBX dahinter.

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

```bash
# Update (im Container oder idempotenter Re-Run des Installers)
pct exec <CTID> -- bash /opt/rufblocker/scripts/update.sh

# Logs anschauen
pct exec <CTID> -- journalctl -u rufblocker -f

# Deinstallation
pct exec <CTID> -- bash /opt/rufblocker/scripts/uninstall.sh
```

**Debug bei Installationsfehlern** (volle Fehlermeldungskette + Trace):
```bash
bash -x rufblocker.sh 2>&1 | tee install-debug.log
pct exec <CTID> -- journalctl -u rufblocker -n 100 --no-pager
```

## ✨ Eigenschaften

- Komplett lokal, keine Cloud nötig
- LXC: Debian 12, 1 vCPU, 512 MiB RAM, 4 GiB Disk, **Thin-Pool bevorzugt**, nächste freie CT-ID
- Reboot-sicher: systemd (`Restart=always`, `After=network-online.target`), Container `onboot=1`
- Idempotent: erneuter Aufruch aktualisiert nur die App
- Fehler pro Quelle werden abgefangen und in der UI angezeigt

## 🧱 Struktur

```
app/        FastAPI-Backend (main.py, blocklist.py, tr064.py)
ui/         React + Vite Frontend (baut nach app/static)
install/    Proxmox-LXC-Installer
deploy/     systemd-Unit + Beispiel-Konfiguration
scripts/    update.sh / uninstall.sh
```

## 📜 Lizenz

MIT
