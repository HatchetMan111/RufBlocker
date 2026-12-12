"""Unit-Tests für die TR-064-Applikationslogik (kein Netz nötig)."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "app"))

import tr064  # noqa: E402


def test_prioritize_mehrquellen_zuerst():
    nums = ["+12025551234", "+4915111111111", "+4915122222222"]
    counts = {"+4915122222222": 3, "+4915111111111": 2}
    out = tr064._prioritize(nums, counts, 2)
    # Mehrfach gemeldete Nummern gewinnen - die deutschen kommen vor der +1
    assert out == ["+4915122222222", "+4915111111111"]


def test_prioritize_unter_limit_unveraendert():
    nums = ["+12025551234", "+4915111111111"]
    assert tr064._prioritize(nums, {}, 500) == nums


def test_prioritize_leer():
    assert tr064._prioritize([], {}, 500) == []


def test_phonebook_xml_escaped():
    xml = tr064._phonebook_xml(["+4915112345678"])
    assert "+4915112345678" in xml
    assert "RufBlocker" in xml
    assert xml.startswith('<?xml version="1.0" encoding="UTF-8"?>')
