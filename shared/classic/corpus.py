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

# Normalize `orchestral`-form seed works into their C0 evaluation genre bucket so the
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
        form = raw.get("form") or "symphony"
        genre = _GENRE_ALIAS.get(form, form)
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


# Deterministic ground truth for track -> work identification, measured against
# the seeded catalogue (curated works plus the Open Opus snapshot), so every
# work that shares a title is a candidate. ``expected_work`` is ``None`` where
# the track does not say enough to name one work. The first cases come from
# the 2026-12-07 probes in docs/internal/classical/HANDOFF.md (Kleiber DG
# reissues, Zelenka/Archiv, Haydn/Hummel Balsom, Saariaho/Nagano); the
# concerto cases from the C45 study of 2026-12-08, where a Shostakovich upload
# was imported as Guarnieri's Piano Concerto No. 2 and Deezer releases of
# Rachmaninoff, Brahms and Shostakovich became interpretations of it.
FIXTURE_TRACK_ASSIGNMENT_CASES: list[dict[str, Any]] = [
    # Beethoven 5 and its neighbours.
    {"title": "Beethoven: Symphony No. 5 in C Minor, Op. 67: I. Allegro con brio", "album_title": "Beethoven: Symphonies Nos. 5 & 7", "artist_name": "Wiener Philharmoniker", "expected_work": "work:beethoven-symphony-5", "expected_movement": 1},
    {"title": "Symphony No. 5 in C minor, Op. 67: III. Scherzo: Allegro", "album_title": "Kleiber Conducts Beethoven", "artist_name": "Carlos Kleiber", "expected_work": "work:beethoven-symphony-5", "expected_movement": 3},
    {"title": "Symphony No. 6 in F Major, Op. 68 (Pastoral): I. Allegro ma non troppo", "album_title": "Beethoven: Symphonies", "artist_name": "Carlos Kleiber", "expected_work": "work:oo-16121", "expected_movement": 1},
    {"title": "Piano Sonata No. 14 in C-Sharp Minor, Op. 27, No. 2 'Moonlight': I. Adagio sostenuto", "album_title": "Beethoven: Piano Sonatas", "artist_name": "Maurizio Pollini", "expected_work": "work:beethoven-sonata-14-moonlight", "expected_movement": 1},
    {"title": "Beethoven: Symphony No. 9, 2nd movement | Paavo Järvi and the Deutsche Kammerphilharmonie Bremen", "album_title": "", "artist_name": "DW Classical Music", "expected_work": "work:beethoven-symphony-9", "expected_movement": 2},
    # Couplings: the track's own composer decides.
    {"title": "Hummel: Trumpet Concerto in E-Flat Major, S. 49: II. Andante", "album_title": "Haydn & Hummel: Trumpet Concertos", "artist_name": "Alison Balsom", "expected_work": "work:hummel-trumpet-concerto", "expected_movement": 2},
    {"title": "Haydn: Trumpet Concerto in E-Flat Major, Hob. VIIe:1: II. Andante", "album_title": "Haydn & Hummel: Trumpet Concertos", "artist_name": "Alison Balsom", "expected_work": "work:haydn-trumpet-concerto", "expected_movement": 2},
    # The release names the composer.
    {"title": "Missa votiva, ZWV 18: I. Kyrie", "album_title": "Zelenka: Missa votiva", "artist_name": "Collegium 1704", "expected_work": "work:zelenka-missa-votiva", "expected_movement": 1},
    {"title": "Missa votiva, ZWV 18: V. Agnus Dei", "album_title": "Zelenka: Missa votiva", "artist_name": "Collegium 1704", "expected_work": "work:zelenka-missa-votiva", "expected_movement": 5},
    {"title": "L'Amour de loin: Act I", "album_title": "Saariaho: L'Amour de loin", "artist_name": "Kent Nagano", "expected_work": "work:saariaho-lamour-de-loin", "expected_movement": 1},
    {"title": "L'Amour de loin: Act V", "album_title": "Saariaho: L'Amour de loin", "artist_name": "Kent Nagano", "expected_work": "work:saariaho-lamour-de-loin", "expected_movement": 5},
    # Piano Concerto No. 2: thirty works share the title.
    {"title": "Shostakovich - Piano Concerto No. 2: II. Andante", "album_title": "", "artist_name": "imusiciki", "expected_work": "work:oo-4034", "expected_movement": 2},
    {"title": "Piano Concerto No. 2: II. Andante", "album_title": "", "artist_name": "imusiciki", "expected_work": None, "expected_movement": None},
    {"title": "Piano Concerto No. 2", "album_title": "", "artist_name": "", "expected_work": None, "expected_movement": None},
    {"title": "Piano Concerto No. 2: I. Decidido", "album_title": "Guarnieri: Piano Concertos Nos. 1-4", "artist_name": "Max Barros", "expected_work": "work:oo-17879", "expected_movement": 1},
    {"title": "Piano Concerto No. 2 in C Minor, Op. 18 : Rachmaninoff: Piano Concerto No. 2 in C Minor, Op. 18: I. Moderato", "album_title": "Rachmaninoff: Piano Concerto No. 2", "artist_name": "Sergei Rachmaninov", "expected_work": "work:rachmaninoff-piano-concerto-2", "expected_movement": 1},
    {"title": "Piano Concerto No. 2 in C minor, Op. 18: II. Adagio sostenuto", "album_title": "", "artist_name": "Yuja Wang", "expected_work": "work:rachmaninoff-piano-concerto-2", "expected_movement": 2},
    {"title": "Piano Concerto No. 2 in B-Flat Major, Op. 83 : Brahms: Piano Concerto No. 2 in B-Flat Major, Op. 83: III. Andante", "album_title": "Brahms: Piano Concerto No. 2", "artist_name": "Krystian Zimerman", "expected_work": "work:oo-7774", "expected_movement": 3},
    # An uploader is not a composer; a credit must be a whole name.
    {"title": "Dmitri Shostakovich - String Quartet No. 8", "album_title": "", "artist_name": "olla-vogala", "expected_work": "work:shostakovich-quartet-8", "expected_movement": None},
    {"title": "Symphony No. 5 in C minor, Op. 67: I. Allegro con brio", "album_title": "", "artist_name": "Herbert von Karajan", "expected_work": "work:beethoven-symphony-5", "expected_movement": 1},
    # One surname, three Bachs: the BWV number belongs to Johann Sebastian.
    {"title": "Bach: Harpsichord Concerto No.1 in D Minor BWV 1052 (Jean Rondeau)", "album_title": "", "artist_name": "Jean Rondeau", "expected_work": "work:oo-9233", "expected_movement": None},
    {"title": "Bach, JS: Harpsichord Concerto No. 1 in D Minor, BWV 1052: III. Allegro", "album_title": "", "artist_name": "Bob van Asperen", "expected_work": "work:oo-9233", "expected_movement": 3},
    # A movement number the catalogue has no movement list for is kept.
    {"title": "Tchaikovsky: Symphony No. 5 in E Minor, Op. 64: II. Andante cantabile con alcuna licenza", "album_title": "", "artist_name": "Berliner Philharmoniker", "expected_work": "work:oo-7638", "expected_movement": 2},
    {"title": "Schubert: Piano Sonata No. 21 In B Flat Major, D.960: I. Molto moderato", "album_title": "", "artist_name": "Alfred Brendel", "expected_work": "work:oo-21380", "expected_movement": 1},
    # Not classical, and nothing to identify.
    {"title": "Digital Love", "album_title": "Discovery", "artist_name": "Daft Punk", "expected_work": None, "expected_movement": None},
]

FIXTURE_ALBUM_MATCH_CASES: list[dict[str, Any]] = [
    {
        "name": "Kleiber DG Beethoven 5 (remastered timing delta)",
        "work_id": "work:beethoven-symphony-5",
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
        "work_id": "work:saariaho-lamour-de-loin",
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
        "work_id": "work:beethoven-symphony-5",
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
    {
        # The live trace of 2026-12-08 (trace:6f78679de30640be): the only album
        # YouTube Music returned for an LPO release of Tchaikovsky's Fifth was
        # a twelve-CD compilation, and the old weighted matcher paired three
        # movements on running time alone, movement II with Dvořák's Largo.
        "name": "Compilation whose running times fit another work (no pairs)",
        "work_id": "work:oo-7638",
        "release_title": "Tchaikovsky 5th Symphony",
        "release_tracks": [
            {"id": "833202372", "title": "Symphony No. 5 In E Minor, Op. 64: I. Andante - Allegro con anima", "duration": 935, "movement_position": 1},
            {"id": "833202382", "title": "Symphony No. 5 In E Minor, Op. 64: II. Andante cantabile, con alcuna licenza - Moderato con anima - Andante mosso - Allegro non tr", "duration": 749, "movement_position": 2},
            {"id": "833202392", "title": "Symphony No. 5 In E Minor, Op. 64: III. Valse: Allegro moderato", "duration": 393, "movement_position": 3},
            {"id": "833202402", "title": "Symphony No. 5 In E Minor, Op. 64: IV. Andante maestoso - Allegro vivace - Molto vivace - Moderato assai e molto maestoso - Presto", "duration": 781, "movement_position": 4},
        ],
        "yt_album": {
            "id": "OLAK5uy_kx-R7r7raN72naUuyJmXVLJ-huE0cJAx0",
            "title": "Album - A Calendar Of Classics - A 12 CD Set Of Romantic Classics For Every Month Of The Year",
            "tracks": [
                {"id": "oehIuB0uUQE", "title": "New World Symphony (Largo)", "duration": 745, "position": 1, "channel": ""},
                {"id": "kWFlkSN_up0", "title": "Concerto In B Flat Major", "duration": 397, "position": 2, "channel": ""},
                {"id": "NVg8YGcBDmM", "title": "Symphony No 5", "duration": 813, "position": 3, "channel": ""},
            ],
        },
        "expected_matched": False,
        "expected_pairs": 0,
    },
]
