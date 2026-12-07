"""Tests for Soundsible Classic classical title & query parser (C9)."""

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


def test_track_title_parsing_and_hard_rejections():
    beethoven_5 = {
        "id": "work:b5",
        "title": "Symphony No. 5 in C minor, Op. 67",
        "title_original": "Symphonie Nr. 5 c-Moll op. 67",
        "catalogue_number": "Op. 67",
        "key": "C minor",
        "movements": [
            {"position": 1, "title": "Allegro con brio"},
            {"position": 2, "title": "Andante con moto"},
            {"position": 3, "title": "Scherzo. Allegro"},
            {"position": 4, "title": "Allegro"},
        ],
    }
    beethoven = {"name": "Ludwig van Beethoven"}

    parsed = parser.parse_track_title("Beethoven: Symphony No. 5, Op. 67: III. Scherzo", "Ludwig van Beethoven")
    assert parsed.composer_prefix == "Beethoven"
    assert parsed.movement_number == 3

    matched = parser.score_track_for_work(
        {"title": "Beethoven: Symphony No. 5 in C Minor, Op. 67: III. Scherzo", "album_title": "Sym 5"},
        beethoven_5,
        beethoven,
    )
    assert matched["matched"] is True
    assert matched["movement_index"] == 3

    # Hard rejection on conflicting Opus / Ordinal / Form / Composer prefix / System
    conflict_op = parser.score_track_for_work({"title": "Beethoven: Symphony No. 6, Op. 68: I. Allegro"}, beethoven_5, beethoven)
    assert conflict_op["matched"] is False

    conflict_form = parser.score_track_for_work({"title": "Beethoven: Piano Concerto: I. Allegro"}, beethoven_5, beethoven)
    assert conflict_form["matched"] is False

    hummel = {
        "id": "work:hummel",
        "title": "Trumpet Concerto in E-flat major, S. 49",
        "catalogue_number": "S. 49",
        "key": "E-flat major",
        "movements": [{"position": 1, "title": "Allegro con spirito"}, {"position": 2, "title": "Andante"}],
    }
    haydn_coupling = parser.score_track_for_work(
        {
            "title": "Haydn: Trumpet Concerto in E-Flat Major, Hob. VIIe:1: II. Andante",
            "album_title": "Haydn & Hummel: Trumpet Concertos",
            "artist_name": "Alison Balsom",
        },
        hummel,
        {"name": "Johann Nepomuk Hummel"},
    )
    assert haydn_coupling["matched"] is False

    assert parser.is_compilation_album_title("50 Classical Relaxation Masterpieces") is True
    assert parser.is_compilation_album_title("Beethoven: Symphonies Nos. 5 & 7") is False
