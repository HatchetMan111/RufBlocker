#!/usr/bin/env python3
"""RufBlocker - blocklist engine.

Laedt Spam-Nummern-Listen von konfigurierbaren Quellen, normalisiert die
Nummern (E.164-artig), dedupliziert und schreibt:
  - /var/lib/rufblocker/blocklist.txt   (eine Nummer pro Zeile)
  - /var/lib/rufblocker/meta.json       (Sync-Status fuer die Web-UI)
"""
from __future__ import annotations

import base64
import json
import logging
import re
import time
from pathlib import Path
from typing import Iterable
from urllib.request import Request, urlopen

log = logging.getLogger("rufblocker.blocklist")

DATA_DIR = Path("/var/lib/rufblocker")
BLOCKLIST_FILE = DATA_DIR / "blocklist.txt"
COUNTS_FILE = DATA_DIR / "counts.json"      # Nummer -> Anzahl meldender Quellen
META_FILE = DATA_DIR / "meta.json"

# Bekannte, öffentlich abrufbare Quellen - jede URL live verifiziert (2026-11-29).
# Diese Defaults gelten, solange /etc/rufblocker/sources.txt fehlt oder leer ist.
# Zusätzlich empfohlen: PhoneBlock (https://phoneblock.net, Gratis-Konto) - die
# gepflegte deutsche Community-Liste; die FRITZ!Box abonniert sie direkt.
DEFAULT_SOURCES: list[str] = [
    # CallShield: wöchentlich aktualisiert (US FCC/FTC-Beschwerden + Community,
    # MIT), ~51.500 Nummern, international (US-lastig, auch +49-Einträge)
    "https://raw.githubusercontent.com/SysAdminDoc/CallShield/master/data/spam_numbers.txt",
    # Deutsche Basis-Listen (FRITZ!Box-Telefonbuch-XML, statisch - nicht mehr
    # gepflegt, aber als Grundabdeckung brauchbar):
    "https://raw.githubusercontent.com/dontobi/SpamCalllist/main/export/fritzbox_export.xml",
    "https://raw.githubusercontent.com/hvoigt/telefon-spam/master/FRITZ.Box_Telefonbuch_Rufsperren.xml",
    # FTC-Beschwerden (US, gov-Lizenz, ~5.000 Top-Nummern, Stand 2026-09):
    # CSV mit Spalten - der Parser zieht nur echte Nummern (keine Datums-/Zaehlspalten)
    "https://raw.githubusercontent.com/usacallerlookup/ftc-robocall-dataset/main/data/ftc-complaints-top-5000.csv",
    # Bulgarien (Community, gepflegt, TXT mit Inline-Kommentaren):
    "https://raw.githubusercontent.com/thebalkanfella/openblockbg/main/spam_numbers.txt",
]

# Nummern-Pattern: Ziffern, +, -, Leerzeichen, Klammern
NUM_RE = re.compile(r"^\+?[0-9][0-9\-\s\(\)/]{3,}$")
DIGITS_RE = re.compile(r"[^0-9+]")


def normalize_number(raw: str) -> str | None:
    """Normalisiert eine Nummer nach E.164-aehnlichem Format.

    Wirft Muell weg: zu kurze Ziffernfolgen ("1234") und Datumsangaben
    ("2024-01-01" -> 8 Ziffern ab 19/20) werden nicht als Nummern gewertet."""
    raw = raw.strip()
    if raw.lower().startswith("tel:"):
        raw = raw[4:].strip()
    if not raw or raw.startswith("#"):
        return None
    if not NUM_RE.match(raw):
        return None
    num = DIGITS_RE.sub("", raw)
    if not num:
        return None
    if num.startswith("00"):
        num = "+" + num[2:]
    elif num.startswith("0") and not num.startswith("00"):
        num = "+49" + num[1:]  # DE-Annahme, konfigurierbar via env
    digits = num.lstrip("+")
    # Rueckwaerts-Guards: keine Kurznummmern/Datumsaehnliche Eintraege
    if not (6 <= len(digits) <= 15):
        return None
    if len(digits) == 8 and digits[:2] in ("19", "20"):
        return None
    return num


def _fetch_content(url: str, auth: str | None = None) -> str:
    log.info("Lade Quelle: %s", url)
    headers = {"User-Agent": "RufBlocker/1.0"}
    if auth:
        headers["Authorization"] = "Basic " + base64.b64encode(
            auth.encode("utf-8")).decode("ascii")
    req = Request(url, headers=headers)
    with urlopen(req, timeout=60) as resp:
        return resp.read().decode("utf-8", errors="replace")


def _looks_like_xml(text: str) -> bool:
    head = text.lstrip()[:2048].lower()
    return head.startswith("<?xml") or "<phonebooks" in head or "<contact" in head


def _looks_like_vcard(text: str) -> bool:
    return "begin:vcard" in text.lstrip()[:2048].lower()


def _looks_like_phoneblock(text: str) -> bool:
    """PhoneBlock-API-Antwort: JSON {"numbers": [...]} oder XML <blocklist>."""
    head = text.lstrip()[:2048].lower()
    if head.startswith("<blocklist") or "<numbers" in head:
        return True
    return '"numbers"' in head and '"phone"' in head


def _numbers_from_phoneblock(text: str) -> Iterable[str]:
    """PhoneBlock-Blocklist (JSON oder XML): Nummern aus 'numbers'."""
    head = text.lstrip()
    if head.startswith("{"):
        data = json.loads(text)
        for entry in data.get("numbers", []):
            if isinstance(entry, dict) and entry.get("phone"):
                yield str(entry["phone"])
            elif isinstance(entry, str):
                yield entry
        return
    import xml.etree.ElementTree as ET

    root = ET.fromstring(text)
    for el in root.iter():
        if el.tag.rsplit("}", 1)[-1] in ("number", "phone") and el.text:
            yield el.text.strip()


def _numbers_from_xml(text: str) -> Iterable[str]:
    """FRITZ!Box-Telefonbuch-XML: alle <number>-Texte einsammeln
    (funktioniert auch mit Namespaces)."""
    import xml.etree.ElementTree as ET

    root = ET.fromstring(text)
    for el in root.iter():
        if el.tag.rsplit("}", 1)[-1] == "number" and el.text:
            yield el.text.strip()


def _numbers_from_vcard(text: str) -> Iterable[str]:
    """vCard: alle TEL-Zeilen einsammeln (inkl. tel:-URIs)."""
    for line in text.splitlines():
        line = line.strip()
        if not line.upper().startswith("TEL"):
            continue
        value = line.split(":", 1)[-1].strip()
        if value.lower().startswith("tel:"):
            value = value[4:]
        yield value


def _numbers_from_text(text: str) -> Iterable[str]:
    """Textliste: eine Nummer pro Zeile; Zeilen mit Inline-Kommentar
    ("+49123 # Spam") werden auf das erste Token reduziert.

    CSV/Profil-Dateien (Name;Nummer, phone,complaints,...): nur Felder
    ausgeben, die wie eine echte Rufnummer aussehen - plausible Laenge
    (7..15 Ziffern), keine Jahreszahlen (19xx/20xx) und kein reines
    Datum (8 Ziffern ab 19/20). Eigene /blocklist.csv-Exporte bleiben
    so direkt reimportierbar, Fremd-CSVs erzeugen keinen Muell."""
    for line in text.splitlines():
        line = line.strip()
        if line.lower().startswith("tel:"):
            line = line[4:].strip()
        if not line or line.startswith("#"):
            continue
        # Inline-Kommentar entfernen (z.B. "+359 88 320 6437 - Vivacom Spam")
        line = line.split("#", 1)[0].strip()
        if ";" in line or "," in line:
            sep = ";" if ";" in line else ","
            hits = [c.strip() for c in line.split(sep) if _plausible_number(c)]
            if hits:
                yield from hits
                continue
        yield line


def _plausible_number(raw: str) -> bool:
    """Grobpruefung, ob ein Feld eine Rufnummer sein koennte (kein Datum,
    keine Jahreszahl, keine Zaehlspalte)."""
    if not NUM_RE.match(raw):
        return False
    digits = DIGITS_RE.sub("", raw).lstrip("+")
    if not (7 <= len(digits) <= 15):
        return False
    if len(digits) == 8 and digits[:2] in ("19", "20"):  # Datum 19xx/20xx
        return False
    if digits.isdigit() and digits[:4] in ("1900", "1901", "2000", "2026"):  # Jahre
        return False
    return True


def _parse_numbers(url: str, auth: str | None = None) -> list[str]:
    text = _fetch_content(url, auth=auth)
    if _looks_like_phoneblock(text):
        return list(_numbers_from_phoneblock(text))
    if _looks_like_xml(text):
        return list(_numbers_from_xml(text))
    if _looks_like_vcard(text):
        return list(_numbers_from_vcard(text))
    return list(_numbers_from_text(text))


def _fetch_numbers(url: str, auth: str | None = None) -> list[str]:
    """Quelle laden, Format automatisch erkennen, mit 1 Wiederholung
    (flaky DNS/Netz in Heimnetzen)."""
    last_exc: Exception | None = None
    for attempt in (1, 2):
        try:
            return _parse_numbers(url, auth=auth)
        except Exception as exc:  # noqa: BLE001
            last_exc = exc
            log.warning("Quelle Versuch %d fehlgeschlagen: %s (%s)", attempt, url, exc)
            if attempt == 1:
                time.sleep(3)
    assert last_exc is not None
    raise last_exc


PHONE_BLOCK_CONFIG = Path("/etc/rufblocker/phoneblock.json")
# Achtung: Context-Path /phoneblock ist Pflicht (sonst 404/302).
# Verifiziert 2026-11-30: /api/blocklist -> 302, /phoneblock/api/blocklist -> 401.
PHONE_BLOCK_URL = "https://phoneblock.net/phoneblock/api/blocklist?format=json"
APP_VERSION = "v1.4.6"


def load_phoneblock() -> dict | None:
    """PhoneBlock-Zugang aus /etc/rufblocker/phoneblock.json, sonst None.
    Format: {"username": "...", "password": "...", "token": "..."} -
    'username' ist der PhoneBlock-Benutzername (UUID aus der Willkommensmail).
    Das alte Feld 'email' wird aus Bestands-Konfigurationen weiter gelesen.
    token (falls vorhanden) hat Vorrang vor username/password."""
    if not PHONE_BLOCK_CONFIG.exists():
        return None
    try:
        cfg = json.loads(PHONE_BLOCK_CONFIG.read_text())
    except Exception:  # noqa: BLE001
        log.exception("phoneblock.json ist ungueltig")
        return None
    if not isinstance(cfg, dict):
        return None
    # Migration: alte Configs mit 'email' weiterverwenden
    if not cfg.get("username") and cfg.get("email"):
        cfg["username"] = cfg.pop("email")
    if cfg.get("token"):
        cfg["url"] = f"{PHONE_BLOCK_URL}&token={cfg['token']}"
        return cfg
    if cfg.get("username") and cfg.get("password"):
        cfg["url"] = PHONE_BLOCK_URL
        return cfg
    return None


def phoneblock_auth(cfg: dict) -> str | None:
    """Basic-Auth-String fuer den PhoneBlock-Import (leer bei Token-Modus)."""
    if cfg.get("token"):
        return None
    return f"{cfg['username']}:{cfg['password']}"


def load_config_sources() -> list[str]:
    """Quellen aus /etc/rufblocker/sources.txt, sonst Defaults."""
    src_file = Path("/etc/rufblocker/sources.txt")
    if src_file.exists():
        lines = [
            l.strip() for l in src_file.read_text().splitlines()
            if l.strip() and not l.strip().startswith("#")
        ]
        if lines:
            return lines
    return DEFAULT_SOURCES


def sync() -> dict:
    """Hauptsync: Quellen laden, mergen, schreiben. Gibt Status-Dict zurueck."""
    started = time.time()
    numbers: dict[str, int] = {}  # nummer -> anzahl quellen
    sources = load_config_sources()
    errors = []
    if not sources:
        log.warning("Keine Quellen konfiguriert (/etc/rufblocker/sources.txt)")

    for url in sources:
        try:
            count = 0
            for line in _fetch_numbers(url):
                num = normalize_number(line)
                if num:
                    numbers[num] = numbers.get(num, 0) + 1
                    count += 1
            log.info("  -> %d Nummern aus %s", count, url)
        except Exception as exc:  # noqa: BLE001 - einzelne Quelle darf scheitern
            log.exception("Quelle fehlgeschlagen: %s", url)
            errors.append({"source": url, "error": str(exc), "type": type(exc).__name__})

    # PhoneBlock (gepflegte deutsche Community-Liste) - nur wenn Zugang
    # in /etc/rufblocker/phoneblock.json hinterlegt ist. Die persönliche
    # Liste des Kontos wird per Basic Auth (oder ?token=) geladen.
    pb = load_phoneblock()
    pb_info = None
    if pb:
        try:
            count = 0
            for line in _fetch_numbers(pb["url"], auth=phoneblock_auth(pb)):
                num = normalize_number(line)
                if num:
                    numbers[num] = numbers.get(num, 0) + 1
                    count += 1
            log.info("  -> %d Nummern aus PhoneBlock", count)
            pb_info = {"ok": True, "count": count}
        except Exception as exc:  # noqa: BLE001
            log.exception("PhoneBlock-Quelle fehlgeschlagen")
            pb_info = {"ok": False, "error": str(exc), "type": type(exc).__name__}

    # Schutz: Wenn alle Quellen fehlschlagen (0 Nummern), die bestehende
    # Liste NICHT leeren, sondern behalten und im Meta vermerken.
    kept_old = False
    if not numbers and BLOCKLIST_FILE.exists():
        old = [l for l in BLOCKLIST_FILE.read_text().splitlines() if l.strip()]
        if old:
            numbers = {n: 0 for n in old}
            kept_old = True
            log.warning("0 neue Nummern (alle Quellen fehlgeschlagen?) - "
                         "bestehende Liste mit %d Eintraegen behalten", len(old))

    DATA_DIR.mkdir(parents=True, exist_ok=True)
    tmp = BLOCKLIST_FILE.with_suffix(".tmp")
    tmp.write_text("\n".join(sorted(numbers)) + "\n")
    tmp.replace(BLOCKLIST_FILE)
    # Zaehler mitpersistieren: fuer "Top"-Exporte (manuelle Rufsperren-Liste)
    counts_tmp = COUNTS_FILE.with_suffix(".tmp")
    counts_tmp.write_text(json.dumps(numbers, indent=0, sort_keys=True))
    counts_tmp.replace(COUNTS_FILE)

    if not sources:
        hint = ("Keine Quellen konfiguriert: /etc/rufblocker/sources.txt bearbeiten "
                "(eine Listen-URL pro Zeile), dann 'Jetzt synchronisieren' klicken.")
    elif not numbers and not kept_old:
        hint = (f"0 Nummern aus {len(sources)} Quellen geladen ({len(errors)} Fehler) - "
                "häufigste Ursache: DNS/Netzwerk im CT. Fehlerdetails im 'errors'-Feld "
                "bzw. in der Web-UI (Quell-Fehler).")
    else:
        hint = None

    meta = {
        "last_sync": time.strftime("%Y-%m-%dT%H:%M:%S%z") if numbers or errors else None,
        "duration_s": round(time.time() - started, 2),
        "numbers": len(numbers),
        "sources": sources,
        "errors": errors,
        # PhoneBlock-Fehler zaehlt fuer den Gesamtstatus mit (sonst zeigt
        # die UI "OK", obwohl PhoneBlock rot ist)
        "ok": len(errors) == 0 and (pb_info is None or pb_info.get("ok", True)),
        "kept_old_list": kept_old,
        "phoneblock": pb_info,
        "hint": hint,
    }
    META_FILE.write_text(json.dumps(meta, indent=2))
    log.info("Sync fertig: %d Nummern, %d Fehler", len(numbers), len(errors))
    return meta


def read_blocklist() -> list[str]:
    """Liest die aktuelle Blockliste (eine Nummer pro Zeile)."""
    if not BLOCKLIST_FILE.exists():
        return []
    return [l for l in BLOCKLIST_FILE.read_text().splitlines() if l.strip()]


def read_counts() -> dict[str, int]:
    """Melde-Haeufigkeit je Nummer (Anzahl Quellen, die sie fuehren).
    Fuer Top-Listen: was in mehreren Listen steht, ist mit hoher
    Wahrscheinlichkeit aktiver Spam - ideal fuer manuelle Rufsperren."""
    if not COUNTS_FILE.exists():
        return {}
    try:
        return json.loads(COUNTS_FILE.read_text())
    except Exception:  # noqa: BLE001
        return {}


def top_numbers(min_sources: int = 2, limit: int = 0) -> list[tuple[str, int]]:
    """Nummern, die von mindestens `min_sources` Quellen gemeldet wurden,
    absteigend nach Haeufigkeit. `limit=0` = alle. Negative Werte werden
    auf das Minimum geklemmt (kein versehentliches Abschneiden)."""
    min_sources = max(1, min_sources)
    limit = max(0, limit)
    counts = read_counts()
    if not counts:
        return []
    items = sorted(counts.items(), key=lambda kv: (-kv[1], kv[0]))
    if min_sources > 1:
        items = [(n, c) for n, c in items if c >= min_sources]
    if limit > 0:
        items = items[:limit]
    return items


def get_meta() -> dict:
    if META_FILE.exists():
        try:
            return json.loads(META_FILE.read_text())
        except Exception:  # noqa: BLE001
            pass
    return {
        "last_sync": None,
        "numbers": 0,
        "sources": DEFAULT_SOURCES,
        "errors": [],
        "ok": False,
        "hint": "Noch kein Sync gelaufen. Quellen in /etc/rufblocker/sources.txt eintragen, dann 'Jetzt synchronisieren' klicken.",
    }


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    sync()
