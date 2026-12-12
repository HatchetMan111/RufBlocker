#!/usr/bin/env python3
"""RufBlocker - TR-064-Push in FRITZ!Boxen.

Pusht die geblockten Nummern als separates Telefonbuch "RufBlocker" in die
FRITZ!Box (Service X_AVM-DE_OnTel). In der Box kann man danach unter
Telefonie > Rufsperren dieses Telefonbuch sperren.

Sicherheit: Es werden NUR eigene, zuvor angelegte RufBlocker-Telefonbücher
angefasst. Die IDs werden in /var/lib/rufblocker/phonebook_ids.json
gespeichert. Fremde/privat angelegte Buecher werden nie geloescht.

Doku: https://fritz.box/html/lua//tr64_docs/TV_X_AVM-DE_OnTel.html
"""
from __future__ import annotations

import base64
import json
import logging
import xml.etree.ElementTree as ET
from pathlib import Path
from urllib.request import Request, urlopen

from blocklist import read_blocklist, read_counts  # noqa: F401  (zentral in blocklist.py)

log = logging.getLogger("rufblocker.tr064")

NS = "urn:dslforum-org:service:X_AVM-DE_OnTel:1"
CONTROL_URL = "/upnp/control/x_contact"
IDS_FILE = Path("/var/lib/rufblocker/phonebook_ids.json")
PHONEBOOK_NAME = "RufBlocker"


def _soap(box_ip: str, user: str, pw: str, action: str, body: str) -> str:
    url = f"http://{box_ip}:49000{CONTROL_URL}"
    envelope = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
        f"<s:Body>{body}</s:Body></s:Envelope>"
    )
    req = Request(url, data=envelope.encode(), method="POST")
    req.add_header("Content-Type", 'text/xml; charset="utf-8"')
    req.add_header("SOAPACTION", f'"{NS}#{action}"')
    cred = base64.b64encode(f"{user}:{pw}".encode()).decode()
    req.add_header("Authorization", f"Basic {cred}")
    with urlopen(req, timeout=30) as resp:
        return resp.read().decode()


def _get_phonebook_list(box_ip: str, user: str, pw: str) -> list[int]:
    body = f'<u:GetPhonebookList xmlns:u="{NS}"></u:GetPhonebookList>'
    resp = _soap(box_ip, user, pw, "GetPhonebookList", body)
    m = ET.fromstring(resp).find(".//NewPhonebookList")
    if m is None or not m.text:
        return []
    return [int(x) for x in m.text.split(",") if x.strip()]


def _delete_phonebook(box_ip: str, user: str, pw: str, pb_id: int) -> None:
    body = (
        f'<u:DeletePhonebook xmlns:u="{NS}">'
        f"<NewPhonebookId>{pb_id}</NewPhonebookId></u:DeletePhonebook>"
    )
    _soap(box_ip, user, pw, "DeletePhonebook", body)


def _add_phonebook(box_ip: str, user: str, pw: str, name: str) -> int:
    body = (
        f'<u:AddPhonebook xmlns:u="{NS}">'
        f"<NewPhonebookName>{name}</NewPhonebookName></u:AddPhonebook>"
    )
    resp = _soap(box_ip, user, pw, "AddPhonebook", body)
    m = ET.fromstring(resp).find(".//NewPhonebookId")
    if m is None:
        raise RuntimeError("AddPhonebook: keine PhonebookId in Antwort")
    return int(m.text)


def _prioritize(numbers: list[str], counts: dict, max_entries: int) -> list[str]:
    """Nummern, die mehrere Quellen melden, zuerst (die wahrscheinlichsten
    Spam-Anrufer). Sonst wuerde die alphabetische Liste bei 500 Eintraegen
    nur +1-Nummern enthalten und keine deutschen."""
    if len(numbers) <= max_entries:
        return list(numbers)
    ordered = sorted(numbers, key=lambda n: (-(counts.get(n, 0)), n))
    return ordered[:max_entries]


def _phonebook_xml(numbers: list[str]) -> str:
    import xml.sax.saxutils as sax

    entries = "".join(
        f"<contact><category>0</category><person><realName>Spam {sax.escape(num)}</realName></person>"
        f'<telephony><number type="home" vanity="" prio="1">{sax.escape(num)}</number></telephony>'
        f"<services/><setup/><mod_time>0</mod_time><uniqueid>{i}</uniqueid></contact>"
        for i, num in enumerate(numbers)
    )
    return (
        '<?xml version="1.0" encoding="UTF-8"?>'
        f'<phonebooks><phonebook><name>{PHONEBOOK_NAME}</name>'
        f"{entries}</phonebook></phonebooks>"
    )


def _set_phonebook_entry(box_ip: str, user: str, pw: str, pb_id: int, xml: str) -> None:
    body = (
        f'<u:SetPhonebookEntryData xmlns:u="{NS}">'
        f"<NewPhonebookId>{pb_id}</NewPhonebookId>"
        f"<NewPhonebookEntryData><![CDATA[{xml}]]></NewPhonebookEntryData>"
        f"</u:SetPhonebookEntryData>"
    )
    _soap(box_ip, user, pw, "SetPhonebookEntryData", body)


def _load_ids() -> dict:
    if IDS_FILE.exists():
        try:
            return json.loads(IDS_FILE.read_text())
        except Exception:  # noqa: BLE001
            pass
    return {}


def _save_ids(ids: dict) -> None:
    IDS_FILE.parent.mkdir(parents=True, exist_ok=True)
    IDS_FILE.write_text(json.dumps(ids))


def push_to_box(box_ip: str, user: str, pw: str, numbers: list[str],
                max_entries: int = 500) -> dict:
    """Pusht die Liste als Telefonbuch in eine Box (idempotent).

    Wird ein eigenes RufBlocker-Telefonbuch wiederverwendet, wenn es noch
    existiert. Fremde Telefonbuecher bleiben unberuehrt."""
    result = {"box": box_ip, "pushed": 0, "mode": "data", "error": None, "reused": False}
    try:
        if len(numbers) > max_entries:
            log.warning("Box %s: Liste auf %d Eintraege begrenzt (FRITZ!OS-Limit) - "
                        "bevorzugt werden Nummern aus mehreren Quellen",
                        box_ip, max_entries)
            numbers = _prioritize(numbers, read_counts(), max_entries)

        existing = set(_get_phonebook_list(box_ip, user, pw))
        ids = _load_ids()
        old_id = ids.get(box_ip)

        pb_id = None
        if old_id is not None and int(old_id) in existing:
            # Eigenes Buch existiert noch -> wiederverwenden (kein Neu-Anlegen)
            pb_id = int(old_id)
            result["reused"] = True
            log.info("Box %s: eigenes Telefonbuch %d wird aktualisiert", box_ip, pb_id)
        else:
            # Altes eigenes Buch (falls noch gelistet) sauber entfernen, dann neu anlegen
            if old_id is not None and int(old_id) not in existing:
                log.info("Box %s: altes eigenes Telefonbuch %d nicht mehr vorhanden", box_ip, old_id)
            pb_id = _add_phonebook(box_ip, user, pw, PHONEBOOK_NAME)
            ids[box_ip] = pb_id
            _save_ids(ids)
            log.info("Box %s: neues Telefonbuch %d angelegt", box_ip, pb_id)

        _set_phonebook_entry(box_ip, user, pw, pb_id, _phonebook_xml(numbers))
        result["pushed"] = len(numbers)
        log.info("Box %s: %d Nummern gepusht", box_ip, len(numbers))
    except Exception as exc:  # noqa: BLE001 - volle Meldung ins Meta
        log.exception("Push an %s fehlgeschlagen", box_ip)
        result["error"] = f"{type(exc).__name__}: {exc}"
    return result


def load_boxes() -> list[dict]:
    """FRITZ!Boxen aus /etc/rufblocker/boxes.json (Liste von {ip,user,pass}).
    Kaputte/leere Datei fuehrt NICHT zum Absturz der API."""
    f = Path("/etc/rufblocker/boxes.json")
    if not f.exists():
        return []
    try:
        data = json.loads(f.read_text())
        boxes = data if isinstance(data, list) else data.get("boxes", [])
        return [b for b in boxes if isinstance(b, dict) and b.get("ip")]
    except Exception as exc:  # noqa: BLE001
        log.warning("boxes.json unlesbar (%s: %s) - TR-064-Push uebersprungen",
                    type(exc).__name__, exc)
        return []


def push_all(numbers: list[str]) -> list[dict]:
    return [push_to_box(b["ip"], b.get("user", ""), b.get("pass", ""), numbers)
            for b in load_boxes()]


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO)
    push_all(read_blocklist())
