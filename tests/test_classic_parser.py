"""Tests for Soundsible Classic classical text parsing (C9)."""

from __future__ import annotations

from shared.classic import parser


def test_catalogue_number_prefixes_and_ordinals():
    cases = [
        ("BWV 1007", [("bwv", "bwv:1007")]),
        ("KV 550 Symphony No. 40", [("k", "k:550")]),
        ("K. 626 Requiem", [("k", "k:626")]),
        ("Op. 67", [("op", "op:67")]),
        ("Op. 27, No. 2", [("op", "op:27:2")]),
        ("D. 911 Winterreise", [("d", "d:911")]),
        ("Hob. XVI:50", [("hob", "hob:xvi:50")]),
        ("RV 269 Spring", [("rv", "rv:269")]),
        ("HWV 56 Messiah", [("hwv", "hwv:56")]),
        ("TWV 55:D1", [("twv", "twv:55:d1")]),
        ("ZWV 18 Missa votiva", [("zwv", "zwv:18")]),
        ("WoO 59 Fur Elise", [("woo", "woo:59")]),
        ("S. 49", [("s", "s:49")]),
        ("Sz. 116", [("sz", "sz:116")]),
        ("BB 123", [("bb", "bb:123")]),
        ("L. 108", [("l", "l:108")]),
        ("Kk. 141", [("kk", "kk:141")]),
        ("B. 178", [("b", "b:178")]),
        ("WAB 109", [("wab", "wab:109")]),
        ("TrV 290", [("trv", "trv:290")]),
        ("WWV 90", [("wwv", "wwv:90")]),
        ("FP 120", [("fp", "fp:120")]),
        ("MWV Q 15", [("mwv", "mwv:q:15")]),
        ("JW 1/7", [("jw", "jw:1:7")]),
        ("CNW 28", [("cnw", "cnw:28")]),
        ("CD 62", [("cd", "cd:62")]),
        ("H. 125", [("h", "h:125")]),
    ]
    for text, expected in cases:
        refs = parser.extract_catalogue_numbers(text)
        got = [(r.system, r.canonical) for r in refs]
        for pair in expected:
            assert pair in got, f"{text!r} -> {got!r}"


def test_keys_ordinals_forms_nicknames_and_movements():
    assert parser.extract_key_signature("Symphony No. 5 in C Minor") == "C minor"
    assert parser.extract_key_signature("Sinfonía n.º 5 en do menor") == "C minor"
    assert parser.extract_key_signature("Sonate in cis-Moll") == "C-sharp minor"
    assert parser.extract_key_signature("Prélude en ré majeur") == "D major"

    assert 5 in parser.extract_ordinals("Fifth Symphony")
    assert 9 in parser.extract_ordinals("Novena Sinfonía")
    # Op. 27 No. 2 must not leak `27` or `2` as standalone work ordinals.
    assert parser.extract_ordinals("Sonata in C-sharp minor, Op. 27, No. 2") == []

    assert "symphony" in parser.extract_forms("Sinfonia No. 40")
    assert "moonlight" in parser.extract_nicknames("Claro de luna")
    assert parser.roman_to_int("IV") == 4
    assert parser.roman_to_int("invalid") is None


def test_compilation_album_titles():
    assert parser.is_compilation_album_title("50 Classical Relaxation Masterpieces") is True
    assert parser.is_compilation_album_title("Beethoven: Symphonies Nos. 5 & 7") is False
