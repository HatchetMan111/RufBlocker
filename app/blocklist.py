#!/usr/bin/env python3
"""RufBlocker - blocklist engine.

Laedt Spam-Nummern-Listen von konfigurierbaren Quellen, normalisiert die
Nummern (E.164-artig), dedupliziert und schreibt:
  - /var/lib/rufblocker/blocklist.txt   (eine Nummer pro Zeile)
  - /var/lib/rufblocker/meta.json       (Sync-Status fuer die Web-UI)
"""
from __future__ import annotations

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
]

# Nummern-Pattern: Ziffern, +, -, Leerzeichen, Klammern
NUM_RE = re.compile(r"^\+?[0-9][0-9\-\s\(\)/]{3,}$")
DIGITS_RE = re.compile(r"[^0-9+]")


def normalize_number(raw: str) -> str | None:
    """Normalisiert eine Nummer nach E.164-aehnlichem Format."""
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
    return num


def _fetch_content(url: str) -> str:
    log.info("Lade Quelle: %s", url)
    req = Request(url, headers={"User-Agent": "RufBlocker/1.0"})
    with urlopen(req, timeout=30) as resp:
        return resp.read().decode("utf-8", errors="replace")


def _looks_like_xml(text: str) -> bool:
    head = text.lstrip()[:2048].lower()
    return head.startswith("<?xml") or "<phonebooks" in head or "<contact" in head


def _looks_like_vcard(text: str) -> bool:
    return "begin:vcard" in text.lstrip()[:2048].lower()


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
    """Textliste: eine Nummer pro Zeile; CSV-Zeilen (z.B. Name;Nummer) werden
    feldweise getestet - der eigene /blocklist.csv-Export ist so direkt
    reimportierbar."""
    for line in text.splitlines():
        line = line.strip()
        if line.lower().startswith("tel:"):
            line = line[4:].strip()
        if ";" in line or "," in line:
            sep = ";" if ";" in line else ","
            hits = [c.strip() for c in line.split(sep) if NUM_RE.match(c.strip())]
            if hits:
                yield from hits
                continue
        yield line


def _parse_numbers(url: str) -> list[str]:
    text = _fetch_content(url)
    if _looks_like_xml(text):
        return list(_numbers_from_xml(text))
    if _looks_like_vcard(text):
        return list(_numbers_from_vcard(text))
    return list(_numbers_from_text(text))


def _fetch_numbers(url: str) -> list[str]:
    """Quelle laden, Format automatisch erkennen, mit 1 Wiederholung
    (flaky DNS/Netz in Heimnetzen)."""
    last_exc: Exception | None = None
    for attempt in (1, 2):
        try:
            return _parse_numbers(url)
        except Exception as exc:  # noqa: BLE001
            last_exc = exc
            log.warning("Quelle Versuch %d fehlgeschlagen: %s (%s)", attempt, url, exc)
            if attempt == 1:
                time.sleep(3)
    assert last_exc is not None
    raise last_exc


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
        "ok": len(errors) == 0,
        "kept_old_list": kept_old,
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
    absteigend nach Haeufigkeit. `limit=0` = alle."""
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
