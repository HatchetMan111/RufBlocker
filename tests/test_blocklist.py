"""Unit-Tests für die RufBlocker-Blocklist-Engine (kein Netz nötig)."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "app"))

import blocklist as bl  # noqa: E402

FRITZ_XML = """<?xml version="1.0" encoding="utf-8"?>
<phonebooks><phonebook name="Rufsperren"><contact><person><realName>Spam 1</realName></person>
<telephony><number type="home" prio="1">+4915112345678</number><number type="work">0152 9876543</number></telephony>
</contact></phonebook></phonebooks>"""

NAMESPACED_XML = """<?xml version="1.0"?>
<ns:phonebooks xmlns:ns="urn:example"><ns:contact><ns:telephony><ns:number>+4915333456789</ns:number></ns:telephony></ns:contact></ns:phonebooks>"""

VCF = (
    "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Spam\r\n"
    "TEL;TYPE=HOME:+4915112345678\r\nTEL:tel:+4915223456789\r\nEND:VCARD\r\n"
)


# ---------- Normalisierung ----------

def test_normalize_de_vorwahl():
    assert bl.normalize_number("015112345678") == "+4915112345678"


def test_normalize_0049():
    assert bl.normalize_number("004915112345678") == "+4915112345678"


def test_normalize_e164_bleibt():
    assert bl.normalize_number("+4915112345678") == "+4915112345678"


def test_normalize_formatierung():
    assert bl.normalize_number("+49 151 2345678") == "+491512345678"
    assert bl.normalize_number("0151 / 234-5678") == "+491512345678"


def test_normalize_tel_uri():
    assert bl.normalize_number("tel:+4915112345678") == "+4915112345678"


def test_normalize_kommentar_und_muell():
    assert bl.normalize_number("# Kommentar") is None
    assert bl.normalize_number("Spam-Text ohne Nummer") is None
    assert bl.normalize_number("") is None
    assert bl.normalize_number("12") is None  # zu kurz


def test_normalize_verwirft_muell():
    # Zu kurze Ziffernfolgen und Datumsangaben duerfen keine Eintraege werden
    assert bl.normalize_number("1234") is None
    assert bl.normalize_number("555") is None
    assert bl.normalize_number("2024-01-01") is None
    assert bl.normalize_number("20240101") is None
    # Echte Nummern bleiben
    assert bl.normalize_number("+4915112345678") == "+4915112345678"
    assert bl.normalize_number("015112345678") == "+4915112345678"
    assert bl.normalize_number("+12025551234") == "+12025551234"


def test_top_numbers_negative_parameter(tmp_path, monkeypatch):
    counts = tmp_path / "counts.json"
    counts.write_text('{"+4915111111111": 3, "+4915122222222": 2}')
    monkeypatch.setattr(bl, "COUNTS_FILE", counts)
    # Negative Werte werden geklemmt statt zu schneiden
    assert len(bl.top_numbers(min_sources=-5, limit=-1)) == 2
    assert len(bl.top_numbers(min_sources=0, limit=0)) == 2


# ---------- Format-Erkennung ----------

def test_looks_like_xml():
    assert bl._looks_like_xml(FRITZ_XML)
    assert bl._looks_like_xml(NAMESPACED_XML)
    assert not bl._looks_like_xml("015112345678\n015211234567\n")


def test_looks_like_vcard():
    assert bl._looks_like_vcard(VCF)
    assert not bl._looks_like_vcard("015112345678\n")


# ---------- Parser ----------

def test_xml_parser():
    nums = set(bl._numbers_from_xml(FRITZ_XML))
    assert nums == {"+4915112345678", "0152 9876543"}


def test_xml_parser_mit_namespace():
    assert list(bl._numbers_from_xml(NAMESPACED_XML)) == ["+4915333456789"]


def test_vcard_parser():
    nums = list(bl._numbers_from_vcard(VCF))
    assert "+4915112345678" in nums
    assert "+4915223456789" in nums  # tel:-URI doppelt geprefixt wird gestrippt


def test_text_eine_nummer_pro_zeile():
    # Kommentare und Leerzeilen werden uebersprungen
    assert list(bl._numbers_from_text("# head\n015112345678\n\n+4915112345678\n")) == [
        "015112345678", "+4915112345678",
    ]


def test_text_csv_zellen():
    # eigener CSV-Export ("Name;Nummer") ist direkt reimportierbar
    nums = list(bl._numbers_from_text("Name;Nummer\nSpam 0151 123;0151 123456\n"))
    assert nums == ["Name;Nummer", "0151 123456"]


def test_text_tel_prefix():
    assert list(bl._numbers_from_text("tel:+4915112345678")) == ["+4915112345678"]


def test_text_inline_kommentar():
    # Einzelne Nummer mit Inline-Kommentar: Token bleibt (Kommentar wird spaeter
    # von normalize_number verworfen, da es kein NUM_RE-Match ist)
    assert list(bl._numbers_from_text("+359 88 320 6437 - Vivacom Spam")) == ["+359 88 320 6437 - Vivacom Spam"]
    # CSV-Zeile mit Kommentar-Feld: nur das Nummernfeld wird ausgegeben
    assert list(bl._numbers_from_text("Spam;+4915112345678;Vivacom")) == ["+4915112345678"]


def test_text_csv_fremd_datum_kein_muell():
    # Fremd-CSV (z.B. FTC): Datums-/Zaehlspalten duerfen keine Nummern werden
    row = "3692166437,1503,1345,89.5,2025-08-01,2026-08-31,40,Reducing your debt"
    hits = [h for h in bl._numbers_from_text(row)]
    assert "3692166437" in hits
    assert "1503" not in hits and "20250801" not in hits and "20260831" not in hits


def test_plausible_number():
    assert bl._plausible_number("+4915112345678")
    assert not bl._plausible_number("1503")        # zu kurz
    assert not bl._plausible_number("20250801")    # Datum
    assert not bl._plausible_number("2026")        # Jahreszahl
    assert not bl._plausible_number("89.5")        # keine Nummer


def test_parse_dispatch_xml(monkeypatch):
    monkeypatch.setattr(bl, "_fetch_content", lambda url, auth=None: FRITZ_XML)
    assert len(bl._parse_numbers("https://example.com/list.xml")) == 2


def test_parse_dispatch_vcard(monkeypatch):
    monkeypatch.setattr(bl, "_fetch_content", lambda url, auth=None: VCF)
    assert len(bl._parse_numbers("https://example.com/list.vcf")) == 2


def test_fetch_numbers_retry(monkeypatch):
    calls = []

    def flaky(url, auth=None):
        calls.append(url)
        if len(calls) == 1:
            raise IOError("flaky DNS")
        return ["+4915112345678"]

    monkeypatch.setattr(bl, "_parse_numbers", flaky)
    monkeypatch.setattr(bl.time, "sleep", lambda s: None)
    assert bl._fetch_numbers("https://example.com/x") == ["+4915112345678"]
    assert len(calls) == 2


def test_fetch_numbers_gibt_auf(monkeypatch):
    def always_fail(url, auth=None):
        raise IOError("tot")

    monkeypatch.setattr(bl, "_parse_numbers", always_fail)
    monkeypatch.setattr(bl.time, "sleep", lambda s: None)
    try:
        bl._fetch_numbers("https://example.com/x")
        raised = False
    except IOError:
        raised = True
    assert raised


# ---------- Defaults ----------

def test_default_sources_format():
    assert len(bl.DEFAULT_SOURCES) >= 1
    for s in bl.DEFAULT_SOURCES:
        assert s.startswith("https://raw.githubusercontent.com/")
        assert " " not in s


def test_config_sources_ueberschreibt_defaults(tmp_path, monkeypatch):
    src = tmp_path / "sources.txt"
    src.write_text("# Kommentar\nhttps://example.com/meine-liste.txt\n")
    real_path = Path

    def fake_path(p):
        if str(p) == "/etc/rufblocker/sources.txt":
            return real_path(str(src))
        return real_path(p)

    monkeypatch.setattr(bl, "Path", fake_path)
    assert bl.load_config_sources() == ["https://example.com/meine-liste.txt"]


# ---------- Top-Listen (manuelle Rufsperren, z. B. Speedport) ----------

def test_top_numbers_leer_ohne_counts(tmp_path, monkeypatch):
    monkeypatch.setattr(bl, "COUNTS_FILE", tmp_path / "counts.json")
    assert bl.top_numbers(min_sources=2) == []


def test_top_numbers_filtert_und_sortiert(tmp_path, monkeypatch):
    counts = tmp_path / "counts.json"
    counts.write_text('{"+4915111111111": 1, "+4915122222222": 3, "+4915133333333": 2}')
    monkeypatch.setattr(bl, "COUNTS_FILE", counts)
    tops = bl.top_numbers(min_sources=2)
    assert [n for n, _ in tops] == ["+4915122222222", "+4915133333333"]
    assert [c for _, c in tops] == [3, 2]


def test_top_numbers_limit(tmp_path, monkeypatch):
    counts = tmp_path / "counts.json"
    counts.write_text('{"+4915111111111": 3, "+4915122222222": 2, "+4915133333333": 2}')
    monkeypatch.setattr(bl, "COUNTS_FILE", counts)
    assert len(bl.top_numbers(min_sources=1, limit=2)) == 2


def test_top_numbers_kaputte_counts(tmp_path, monkeypatch):
    counts = tmp_path / "counts.json"
    counts.write_text("kein json")
    monkeypatch.setattr(bl, "COUNTS_FILE", counts)
    assert bl.top_numbers(min_sources=2) == []


# ---------- PhoneBlock ----------

PB_JSON = '{"numbers": [{"phone": "+4915112345678", "votes": 5}, {"phone": "+4915198765432"}], "version": 42}'
PB_XML = '<?xml version="1.0"?><blocklist><numbers><phone>+4915112345678</phone><phone>+4915198765432</phone></numbers></blocklist>'


def test_phoneblock_json_parser():
    assert list(bl._numbers_from_phoneblock(PB_JSON)) == ["+4915112345678", "+4915198765432"]


def test_phoneblock_xml_parser():
    assert list(bl._numbers_from_phoneblock(PB_XML)) == ["+4915112345678", "+4915198765432"]


def test_phoneblock_erkennung():
    assert bl._looks_like_phoneblock(PB_JSON)
    assert bl._looks_like_phoneblock(PB_XML)
    assert not bl._looks_like_phoneblock("015112345678\n")


def test_phoneblock_parse_dispatch(monkeypatch):
    monkeypatch.setattr(bl, "_fetch_content", lambda url, auth=None: PB_JSON)
    assert len(bl._parse_numbers("https://phoneblock.net/api/blocklist")) == 2


def test_phoneblock_auth_header(monkeypatch):
    seen = {}

    def fake_fetch(url, auth=None):
        seen["auth"] = auth
        return PB_JSON

    monkeypatch.setattr(bl, "_fetch_content", fake_fetch)
    bl._fetch_numbers("https://x", auth="a@b.de:pw")
    assert seen["auth"] == "a@b.de:pw"


def test_phoneblock_config_token(tmp_path, monkeypatch):
    cfg = tmp_path / "phoneblock.json"
    cfg.write_text('{"token": "abc123"}')
    monkeypatch.setattr(bl, "PHONE_BLOCK_CONFIG", cfg)
    pb = bl.load_phoneblock()
    assert pb["url"] == bl.PHONE_BLOCK_URL + "&token=abc123"
    assert bl.phoneblock_auth(pb) is None


def test_phoneblock_config_basic(tmp_path, monkeypatch):
    cfg = tmp_path / "phoneblock.json"
    cfg.write_text('{"username": "uuid-1234", "password": "pw"}')
    monkeypatch.setattr(bl, "PHONE_BLOCK_CONFIG", cfg)
    pb = bl.load_phoneblock()
    assert pb["url"] == bl.PHONE_BLOCK_URL
    assert bl.phoneblock_auth(pb) == "uuid-1234:pw"


def test_phoneblock_config_migration_email(tmp_path, monkeypatch):
    # Bestands-Config mit altem Feld 'email' wird weiter gelesen
    cfg = tmp_path / "phoneblock.json"
    cfg.write_text('{"email": "uuid-alt", "password": "pw"}')
    monkeypatch.setattr(bl, "PHONE_BLOCK_CONFIG", cfg)
    pb = bl.load_phoneblock()
    assert pb["username"] == "uuid-alt"
    assert "email" not in pb
    assert bl.phoneblock_auth(pb) == "uuid-alt:pw"


def test_phoneblock_url_hat_context_path():
    # Regression: ohne /phoneblock liefert der Server 302/404 statt 401
    assert bl.PHONE_BLOCK_URL.startswith("https://phoneblock.net/phoneblock/api/blocklist")
    assert "?format=json" in bl.PHONE_BLOCK_URL
    assert "/api/blocklist" not in bl.PHONE_BLOCK_URL.replace("/phoneblock/api/blocklist", "")


def test_phoneblock_config_unvollstaendig(tmp_path, monkeypatch):
    cfg = tmp_path / "phoneblock.json"
    cfg.write_text('{"username": "uuid-1234"}')
    monkeypatch.setattr(bl, "PHONE_BLOCK_CONFIG", cfg)
    assert bl.load_phoneblock() is None


def test_phoneblock_config_kaputt(tmp_path, monkeypatch):
    cfg = tmp_path / "phoneblock.json"
    cfg.write_text("kein json")
    monkeypatch.setattr(bl, "PHONE_BLOCK_CONFIG", cfg)
    assert bl.load_phoneblock() is None


def test_phoneblock_ohne_config(tmp_path, monkeypatch):
    monkeypatch.setattr(bl, "PHONE_BLOCK_CONFIG", tmp_path / "fehlt.json")
    assert bl.load_phoneblock() is None
