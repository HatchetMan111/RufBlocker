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
META_FILE = DATA_DIR / "meta.json"

# Standard-Quellen: leer, bewusst konfigurierbar über /etc/rufblocker/sources.txt
# (eine Text-Liste pro Zeile: eine Nummer pro Zeile, '#' = Kommentar).
# Die Web-UI zeigt einen Hinweis, solange keine Quelle konfiguriert ist.
DEFAULT_SOURCES: list[str] = []

# Nummern-Pattern: Ziffern, +, -, Leerzeichen, Klammern
NUM_RE = re.compile(r"^\+?[0-9][0-9\-\s\(\)/]{3,}$")
DIGITS_RE = re.compile(r"[^0-9+]")


def normalize_number(raw: str) -> str | None:
    """Normalisiert eine Nummer nach E.164-aehnlichem Format."""
    raw = raw.strip()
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


def _fetch_lines(url: str) -> Iterable[str]:
    log.info("Lade Quelle: %s", url)
    req = Request(url, headers={"User-Agent": "RufBlocker/1.0"})
    with urlopen(req, timeout=30) as resp:
        for line in resp.read().decode("utf-8", errors="replace").splitlines():
            yield line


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
            for line in _fetch_lines(url):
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

    meta = {
        "last_sync": time.strftime("%Y-%m-%dT%H:%M:%S%z") if numbers or errors else None,
        "duration_s": round(time.time() - started, 2),
        "numbers": len(numbers),
        "sources": sources,
        "errors": errors,
        "ok": len(errors) == 0,
        "kept_old_list": kept_old,
        "hint": None if sources else "Keine Quellen konfiguriert: /etc/rufblocker/sources.txt bearbeiten (eine Listen-URL pro Zeile), dann 'Jetzt synchronisieren' klicken.",
    }
    META_FILE.write_text(json.dumps(meta, indent=2))
    log.info("Sync fertig: %d Nummern, %d Fehler", len(numbers), len(errors))
    return meta


def read_blocklist() -> list[str]:
    """Liest die aktuelle Blockliste (eine Nummer pro Zeile)."""
    if not BLOCKLIST_FILE.exists():
        return []
    return [l for l in BLOCKLIST_FILE.read_text().splitlines() if l.strip()]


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
