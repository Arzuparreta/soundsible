"""C0 measurement corpus: 50 works across periods/genres + deterministic ground-truth cases."""

from __future__ import annotations

from typing import Any

from shared.classic.seed_data import SEED_COMPOSERS, SEED_WORKS

CORPUS_GENRES = (
    "symphony",
    "concerto",
    "chamber",
    "solo_keyboard",
    "mass",
    "opera",
    "lied",
    "contemporary",
)

# Normalize `orchestral` seed works into their C0 evaluation genre bucket so the
# corpus spans every requested genre cleanly.
_GENRE_ALIAS = {
    "orchestral": "symphony",
}


def build_corpus_works() -> list[dict[str, Any]]:
    """Return a balanced 50-work C0 corpus spanning all 8 classical genres."""
    by_composer = {c["id"]: c for c in SEED_COMPOSERS}
    by_genre: dict[str, list[dict[str, Any]]] = {g: [] for g in CORPUS_GENRES}
    for raw in SEED_WORKS:
        composer = by_composer.get(raw["composer_id"], {})
        genre = _GENRE_ALIAS.get(raw.get("genre") or "symphony", raw.get("genre") or "symphony")
        if genre not in by_genre:
            genre = "symphony"
        by_genre[genre].append({
            **raw,
            "corpus_genre": genre,
            "composer": composer,
        })

    # Round-robin across genres until 50 works are selected so every genre
    # (including lied and contemporary) is represented.
    selected: list[dict[str, Any]] = []
    idx = 0
    while len(selected) < 50:
        added_round = False
        for genre in CORPUS_GENRES:
            bucket = by_genre[genre]
            if idx < len(bucket):
                selected.append(bucket[idx])
                added_round = True
                if len(selected) == 50:
                    break
        if not added_round:
            break
        idx += 1
    return selected


# Deterministic ground-truth cases grounded in the 2026-12-07 probes recorded
# in docs/internal/classical/HANDOFF.md (Kleiber DG reissues, Zelenka/Archiv,
# Haydn/Hummel Balsom, Saariaho/Nagano scrambled track order, conflicting work traps).
FIXTURE_TRACK_ASSIGNMENT_CASES: list[dict[str, Any]] = [
    {
        "work_id": "work:beethoven-symphony-5",
        "tracks": [
            {"title": "Beethoven: Symphony No. 5 in C Minor, Op. 67: I. Allegro con brio", "album_title": "Beethoven: Symphonies Nos. 5 & 7", "artist_name": "Wiener Philharmoniker", "expected_match": True, "expected_movement": 1},
            {"title": "Symphony No. 5 in C minor, Op. 67: III. Scherzo: Allegro", "album_title": "Kleiber Conducts Beethoven", "artist_name": "Carlos Kleiber", "expected_match": True, "expected_movement": 3},
            {"title": "Symphony No. 6 in F Major, Op. 68 (Pastoral): I. Allegro ma non troppo", "album_title": "Beethoven: Symphonies", "artist_name": "Carlos Kleiber", "expected_match": False, "expected_movement": None},
            {"title": "Beethoven: Symphony No. 7 in A Major, Op. 92: II. Allegretto", "album_title": "Beethoven: Symphonies Nos. 5 & 7", "artist_name": "Wiener Philharmoniker", "expected_match": False, "expected_movement": None},
        ],
    },
    {
        "work_id": "work:beethoven-sonata-14-moonlight",
        "tracks": [
            {"title": "Piano Sonata No. 14 in C-Sharp Minor, Op. 27, No. 2 'Moonlight': I. Adagio sostenuto", "album_title": "Beethoven: Piano Sonatas", "artist_name": "Maurizio Pollini", "expected_match": True, "expected_movement": 1},
            {"title": "Piano Sonata No. 13 in E-Flat Major, Op. 27, No. 1: I. Andante", "album_title": "Beethoven: Piano Sonatas", "artist_name": "Maurizio Pollini", "expected_match": False, "expected_movement": None},
        ],
    },
    {
        "work_id": "work:hummel-trumpet-concerto",
        "tracks": [
            {"title": "Hummel: Trumpet Concerto in E-Flat Major, S. 49: II. Andante", "album_title": "Haydn & Hummel: Trumpet Concertos", "artist_name": "Alison Balsom", "expected_match": True, "expected_movement": 2},
            {"title": "Haydn: Trumpet Concerto in E-Flat Major, Hob. VIIe:1: II. Andante", "album_title": "Haydn & Hummel: Trumpet Concertos", "artist_name": "Alison Balsom", "expected_match": False, "expected_movement": None},
        ],
    },
    {
        "work_id": "work:zelenka-missa-votiva",
        "tracks": [
            {"title": "Missa votiva, ZWV 18: I. Kyrie", "album_title": "Zelenka: Missa votiva", "artist_name": "Collegium 1704", "expected_match": True, "expected_movement": 1},
            {"title": "Missa votiva, ZWV 18: V. Agnus Dei", "album_title": "Zelenka: Missa votiva", "artist_name": "Collegium 1704", "expected_match": True, "expected_movement": 5},
        ],
    },
    {
        "work_id": "work:saariaho-lamour-de-loin",
        "tracks": [
            {"title": "L'Amour de loin: Act I", "album_title": "Saariaho: L'Amour de loin", "artist_name": "Kent Nagano", "expected_match": True, "expected_movement": 1},
            {"title": "L'Amour de loin: Act V", "album_title": "Saariaho: L'Amour de loin", "artist_name": "Kent Nagano", "expected_match": True, "expected_movement": 5},
        ],
    },
]

FIXTURE_ALBUM_MATCH_CASES: list[dict[str, Any]] = [
    {
        "name": "Kleiber DG Beethoven 5 (remastered timing delta)",
        "release_title": "Beethoven: Symphonies Nos. 5 & 7",
        "release_tracks": [
            {"id": "dz-1", "title": "Symphony No. 5 in C Minor, Op. 67: I. Allegro con brio", "duration": 439, "movement_position": 1},
            {"id": "dz-2", "title": "Symphony No. 5 in C Minor, Op. 67: II. Andante con moto", "duration": 594, "movement_position": 2},
            {"id": "dz-3", "title": "Symphony No. 5 in C Minor, Op. 67: III. Scherzo: Allegro", "duration": 308, "movement_position": 3},
            {"id": "dz-4", "title": "Symphony No. 5 in C Minor, Op. 67: IV. Allegro", "duration": 660, "movement_position": 4},
        ],
        "yt_album": {
            "id": "MPREb_kleiber",
            "title": "Beethoven: Symphonies Nos. 5 & 7",
            "tracks": [
                {"id": "ytVidBeeth01", "title": "Symphony No. 5 in C Minor, Op. 67: I. Allegro con brio", "duration": 442, "position": 1, "channel": "Herbert von Karajan"},
                {"id": "ytVidBeeth02", "title": "Symphony No. 5 in C Minor, Op. 67: II. Andante con moto", "duration": 602, "position": 2, "channel": "Herbert von Karajan"},
                {"id": "ytVidBeeth03", "title": "Symphony No. 5 in C Minor, Op. 67: III. Allegro", "duration": 309, "position": 3, "channel": "Herbert von Karajan"},
                {"id": "ytVidBeeth04", "title": "Symphony No. 5 in C Minor, Op. 67: IV. Allegro", "duration": 662, "position": 4, "channel": "Herbert von Karajan"},
            ],
        },
        "expected_matched": True,
    },
    {
        "name": "Saariaho / Nagano (reordered tracks on YouTube Music)",
        "release_title": "Saariaho: L'Amour de loin",
        "release_tracks": [
            {"id": "dz-s1", "title": "L'Amour de loin: Act I", "duration": 1420, "movement_position": 1},
            {"id": "dz-s2", "title": "L'Amour de loin: Act II", "duration": 1280, "movement_position": 2},
            {"id": "dz-s3", "title": "L'Amour de loin: Act III", "duration": 1610, "movement_position": 3},
            {"id": "dz-s4", "title": "L'Amour de loin: Act IV", "duration": 1350, "movement_position": 4},
            {"id": "dz-s5", "title": "L'Amour de loin: Act V", "duration": 1190, "movement_position": 5},
        ],
        "yt_album": {
            "id": "MPREb_saariaho",
            "title": "Saariaho: L'Amour de loin",
            "tracks": [
                {"id": "ytSaariaho05", "title": "L'Amour de loin: Act V", "duration": 1192, "position": 1, "channel": "Wrong Channel"},
                {"id": "ytSaariaho03", "title": "L'Amour de loin: Act III", "duration": 1608, "position": 2, "channel": "Wrong Channel"},
                {"id": "ytSaariaho01", "title": "L'Amour de loin: Act I", "duration": 1424, "position": 3, "channel": "Wrong Channel"},
                {"id": "ytSaariaho04", "title": "L'Amour de loin: Act IV", "duration": 1348, "position": 4, "channel": "Wrong Channel"},
                {"id": "ytSaariaho02", "title": "L'Amour de loin: Act II", "duration": 1281, "position": 5, "channel": "Wrong Channel"},
            ],
        },
        "expected_matched": True,
    },
    {
        "name": "Wrong performance / duration mismatch (abstain)",
        "release_title": "Beethoven: Symphonies Nos. 5 & 7",
        "release_tracks": [
            {"id": "dz-1", "title": "Symphony No. 5: I. Allegro con brio", "duration": 439, "movement_position": 1},
            {"id": "dz-2", "title": "Symphony No. 5: II. Andante con moto", "duration": 594, "movement_position": 2},
            {"id": "dz-3", "title": "Symphony No. 5: III. Scherzo", "duration": 308, "movement_position": 3},
            {"id": "dz-4", "title": "Symphony No. 5: IV. Allegro", "duration": 660, "movement_position": 4},
        ],
        "yt_album": {
            "id": "MPREb_wrong",
            "title": "Best Classical Relaxing Hits",
            "tracks": [
                {"id": "ytWrong00001", "title": "Piano Sonata No. 14", "duration": 320, "position": 1, "channel": ""},
                {"id": "ytWrong00002", "title": "Spring Waltz", "duration": 210, "position": 2, "channel": ""},
            ],
        },
        "expected_matched": False,
    },
]
