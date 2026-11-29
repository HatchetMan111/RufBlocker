#!/usr/bin/env python3
"""RufBlocker - FastAPI Backend.

- Serviert die gebaute React-UI aus app/static
- /api/status   -> Sync-Status, Boxen-Status
- /api/refresh  -> manueller Sync + Push (POST)
- /blocklist.txt-> FRITZ-kompatible Textliste
- /blocklist.xml-> FRITZ-Telefonbuch-XML
- Hintergrund-Sync alle SYNC_INTERVAL Sekunden (Default 21600 = 6h)
"""
from __future__ import annotations

import asyncio
import logging
import os
import platform
from pathlib import Path

from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.responses import JSONResponse, PlainTextResponse
from fastapi.staticfiles import StaticFiles

import blocklist
import tr064

logging.basicConfig(
    level=logging.INFO, format="%(asctime)s %(levelname)s [%(name)s] %(message)s"
)
log = logging.getLogger("rufblocker")

STATIC_DIR = Path(__file__).parent / "static"
SYNC_INTERVAL = int(os.environ.get("SYNC_INTERVAL", "21600"))
HTTP_PORT = int(os.environ.get("PORT", "8181"))


async def _sync_and_push() -> dict:
    meta = await asyncio.to_thread(blocklist.sync)
    numbers = tr064.read_blocklist()
    boxes = await asyncio.to_thread(tr064.push_all, numbers)
    meta["boxes"] = boxes
    return meta


async def _background_loop() -> None:
    while True:
        try:
            await _sync_and_push()
        except Exception:  # noqa: BLE001
            log.exception("Hintergrund-Sync fehlgeschlagen")
        await asyncio.sleep(SYNC_INTERVAL)


@asynccontextmanager
async def lifespan(_app: FastAPI):
    blocklist.DATA_DIR.mkdir(parents=True, exist_ok=True)
    task = asyncio.create_task(_background_loop())
    yield
    task.cancel()


app = FastAPI(title="RufBlocker", docs_url="/api/docs", lifespan=lifespan)


@app.get("/api/status")
async def status() -> dict:
    meta = blocklist.get_meta()
    meta["interval_s"] = SYNC_INTERVAL
    meta["port"] = HTTP_PORT
    meta["boxes_configured"] = len(tr064.load_boxes())
    meta["host"] = platform.node()
    return meta


@app.post("/api/refresh")
async def refresh() -> JSONResponse:
    try:
        meta = await _sync_and_push()
        return JSONResponse(meta)
    except Exception as exc:  # noqa: BLE001 - volle Kette an die UI
        log.exception("Manueller Refresh fehlgeschlagen")
        return JSONResponse(
            {"ok": False, "error": f"{type(exc).__name__}: {exc}"}, status_code=500
        )


@app.get("/blocklist.txt", response_class=PlainTextResponse)
async def blocklist_txt() -> str:
    nums = tr064.read_blocklist()
    return "\n".join(nums) + ("\n" if nums else "")


@app.get("/blocklist.csv", response_class=PlainTextResponse)
async def blocklist_csv() -> PlainTextResponse:
    """CSV (Name;Nummer) - fuer Import in Router/Ouebersichten/Tabellen."""
    nums = tr064.read_blocklist()
    rows = "\n".join(f"Spam {n};{n}" for n in nums)
    return PlainTextResponse("Name;Nummer\n" + rows + ("\n" if nums else ""),
                             media_type="text/csv")


@app.get("/blocklist.vcf", response_class=PlainTextResponse)
async def blocklist_vcf() -> PlainTextResponse:
    """vCard 3.0 - Kontakte-Import fuer iOS/Android/Nextcloud und
    Call-Blocker-Apps (z.B. 'Should I Answer', 'Call Blocker')."""
    nums = tr064.read_blocklist()
    cards = "\r\n".join(
        "BEGIN:VCARD\r\nVERSION:3.0\r\n"
        f"FN:Spam {n}\r\nN:Spam;{n};;;\r\nTEL;TYPE=HOME:{n}\r\n"
        "CATEGORIES:RufBlocker,Spam\r\nEND:VCARD"
        for n in nums
    )
    return PlainTextResponse(cards, media_type="text/vcard")


@app.get("/blocklist.json")
async def blocklist_json() -> list[str]:
    return tr064.read_blocklist()


@app.get("/blocklist.top.csv", response_class=PlainTextResponse)
async def blocklist_top_csv(min_sources: int = 2, limit: int = 0) -> PlainTextResponse:
    """Top-Nummern (Name;Nummer) - nur Nummern, die mehrere Quellen melden,
    absteigend nach Haeufigkeit. Fuer Router mit wenigen manuellen
    Rufsperren-Eintraegen (z. B. Speedport: meist <= 20).
    Parameter: min_sources (Default 2), limit (Default 0 = alle)."""
    items = blocklist.top_numbers(min_sources=min_sources, limit=limit)
    rows = "\n".join(f"Spam ({c} Listen);{n}" for n, c in items)
    return PlainTextResponse("Name;Nummer\n" + rows + ("\n" if items else ""),
                             media_type="text/csv")


@app.get("/blocklist.xml")
async def blocklist_xml() -> PlainTextResponse:
    import xml.sax.saxutils as sax

    nums = tr064.read_blocklist()
    entries = "".join(
        f"<contact><person><realName>Spam {i}</realName></person>"
        f'<telephony><number type="home" prio="1">{sax.escape(n)}</number></telephony></contact>'
        for i, n in enumerate(nums)
    )
    xml = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        f'<phonebooks><phonebook><name>RufBlocker</name>{entries}</phonebook></phonebooks>'
    )
    return PlainTextResponse(xml, media_type="text/xml")


if (STATIC_DIR / "index.html").exists():
    app.mount("/", StaticFiles(directory=str(STATIC_DIR), html=True), name="ui")
else:  # noqa: no UI built
    @app.get("/")
    async def fallback() -> PlainTextResponse:
        return PlainTextResponse(
            "RufBlocker laeuft (UI nicht gebaut). API: /api/status, /api/refresh, /blocklist.txt"
        )
