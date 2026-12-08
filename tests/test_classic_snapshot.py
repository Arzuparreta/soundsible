"""Tests for the Open Opus snapshot layer of the Classic catalogue, movement
inference from releases, and the catalogue routes built on them."""

from __future__ import annotations

from shared.classic import catalogue, interpretations
from shared.classic.identification import WorkIdentifier
from shared.classic.seed_data import EPOCHS
from shared.classic.snapshot import build_catalogue_seed, load_openopus_snapshot, tidy_catalogue_numbers, tidy_title


def test_snapshot_merges_with_curated_layer_without_duplicates():
    composers, works = build_catalogue_seed()
    ids = [c["id"] for c in composers]
    assert len(ids) == len(set(ids))
    assert len(composers) >= 200
    assert len(works) >= 20000

    beethovens = [c for c in composers if "Beethoven" in c["name"]]
    assert [c["id"] for c in beethovens] == ["composer:beethoven"]
    beethoven = beethovens[0]
    # The curated composer keeps its id and gains the Open Opus identity and period.
    assert beethoven["openopus_id"]
    assert beethoven["epoch"] in EPOCHS

    fifth = next(w for w in works if w["id"] == "work:beethoven-symphony-5")
    assert fifth["openopus_id"]
    assert fifth["movements"], "curated movements survive the merge"
    # The Open Opus copy of a curated work is not listed a second time.
    assert not any(w["id"] == f"work:oo-{fifth['openopus_id']}" for w in works)


def test_each_curated_work_replaces_the_same_piece_and_never_a_set():
    _, works = build_catalogue_seed()
    by_id = {w["id"]: w for w in works}
    titles = {w["openopus_id"]: w["title"] for w in works if w["id"].startswith("work:oo-")}

    def replaced(work_id: str) -> str | None:
        """Title of the Open Opus work the curated one replaced, read from the raw snapshot."""
        oo_id = by_id[work_id].get("openopus_id")
        if not oo_id:
            return None
        assert oo_id not in titles, "the replaced Open Opus work is not listed again"
        return next(
            w["title"]
            for c in load_openopus_snapshot()["composers"]
            for w in c.get("works") or []
            if str(w["id"]) == oo_id
        )

    # Listed in Open Opus under its nickname only; "op. 8, nos. 5-12" also carries Op. 8.
    assert replaced("work:vivaldi-four-seasons") == "The Four Seasons"
    # Open Opus adds the catalogue number after a comma.
    assert replaced("work:monteverdi-vespro-1610") == "Vespro della beata Vergine, SV206"
    assert replaced("work:verdi-requiem") == "Requiem"
    # Overture I is one piece of Tafelmusik, not the whole collection.
    assert "TWV" in (replaced("work:telemann-tafelmusik-e1") or "")
    # A single prelude and fugue never takes the place of a whole book (BWV 846-869).
    assert replaced("work:bach-wtc-1-prelude-1") is None
    assert any("BWV 846-869" in w["title"] for w in works)


def test_catalogue_numbers_are_written_the_conventional_way():
    assert tidy_catalogue_numbers("Toccata and Fugue in D minor, BWV.565") == "Toccata and Fugue in D minor, BWV 565"
    assert tidy_catalogue_numbers("Sonata in A major, K.428, L.131") == "Sonata in A major, K. 428, L. 131"
    assert tidy_catalogue_numbers('Keyboard Trio, Hob.XV:25, "Gypsy Trio"') == 'Keyboard Trio, Hob. XV:25, "Gypsy Trio"'
    # A dot that does not introduce a catalogue number is left alone.
    assert tidy_catalogue_numbers("In honorem S. Ludovici") == "In honorem S. Ludovici"
    assert tidy_catalogue_numbers("Pro omnibus festis B.V.M.") == "Pro omnibus festis B.V.M."


def test_open_opus_titles_are_written_like_the_curated_ones():
    assert tidy_title('Piano Sonata no. 21 in C major, op. 53, "Waldstein"') == "Piano Sonata No. 21 in C major, Op. 53 (Waldstein)"
    assert tidy_title("Piano Trio no. 7 in B flat major, op. 97") == "Piano Trio No. 7 in B-flat major, Op. 97"
    assert tidy_title("String Quintet in C major, D.956, op. posth.163") == "String Quintet in C major, D. 956, Op. posth.163"
    # Words that only look like a number or a key stay as they are.
    assert tidy_title("A minor piece for no one") == "A minor piece for no one"
    _, works = build_catalogue_seed()
    waldstein = next(w for w in works if w["title"].startswith("Piano Sonata No. 21 in C major, Op. 53"))
    assert waldstein["nickname"] == "Waldstein"


def test_catalogue_store_lists_periods_composers_and_paged_works(isolated_runtime):
    store = catalogue.get_catalogue_store()
    epochs = store.list_epochs()
    assert epochs == [e for e in EPOCHS if e in epochs]

    chronological = store.list_composers(order="chronological", limit=500)
    births = [c["birth_year"] for c in chronological if c.get("birth_year")]
    assert births == sorted(births)

    bach = store.get_composer("composer:bach", with_works=True)
    assert bach is not None
    assert bach["work_count"] > 500
    assert bach["works"], "essential works come with the composer"
    assert {g["genre"] for g in bach["genres"]} <= {"Orchestral", "Chamber", "Keyboard", "Vocal", "Stage"}

    first = store.list_works(composer_id="composer:bach", genre="Keyboard", limit=20, offset=0)
    second = store.list_works(composer_id="composer:bach", genre="Keyboard", limit=20, offset=20)
    assert len(first) == 20 and second
    assert not {w["id"] for w in first} & {w["id"] for w in second}
    assert all(w["genre"] == "Keyboard" for w in first + second)

    suite = store.search_catalogue("Bach BWV 1007")
    assert any("BWV 1007" in w["title"] for w in suite["works"])
    store.close()


def _album(album_id: int, tracks: list[tuple[str, int]], *, extra: list[str] = ()) -> tuple[dict, list[dict]]:
    composer = "Johann Sebastian Bach"
    album = {"id": album_id, "title": "Bach: Cello Suites", "contributors": [{"name": composer}]}
    rows = [
        {"id": album_id * 100 + i, "title": title, "duration": duration, "track_position": i, "disk_number": 1}
        for i, (title, duration) in enumerate(tracks, start=1)
    ]
    rows += [
        {"id": album_id * 100 + 50 + i, "title": title, "duration": 120, "track_position": len(tracks) + i, "disk_number": 1}
        for i, title in enumerate(extra, start=1)
    ]
    return album, rows


def test_movements_are_inferred_from_the_releases_that_agree(isolated_runtime):
    store = catalogue.get_catalogue_store()
    suite = next(w for w in store.search_catalogue("Bach BWV 1007")["works"] if "BWV 1007" in w["title"])
    work = store.get_work(suite["id"])
    assert work is not None and not work["movements"]
    names = ["Prélude", "Allemande", "Courante", "Sarabande", "Menuet I & II", "Gigue"]

    def suite_tracks(durations: list[int]) -> list[tuple[str, int]]:
        return [
            (f"Cello Suite No. 1 in G Major, BWV 1007: {roman}. {name}", d)
            for roman, name, d in zip(["I", "II", "III", "IV", "V", "VI"], names, durations)
        ]

    albums = [
        _album(1, suite_tracks([150, 260, 160, 170, 190, 110]), extra=["Cello Suite No. 2 in D Minor, BWV 1008: I. Prélude"]),
        _album(2, suite_tracks([140, 250, 150, 180, 200, 100])),
        # One release swaps two movement titles; the others outvote it.
        _album(3, [(t.replace("Allemande", "@").replace("Courante", "Allemande").replace("@", "Courante"), d)
                   for t, d in suite_tracks([160, 270, 170, 160, 210, 120])]),
        # A release with only the Prélude must not shorten the work.
        _album(4, suite_tracks([155])[:1]),
    ]
    identifier = WorkIdentifier(store)
    movements = interpretations.infer_movements_from_releases(albums, work, identifier=identifier)
    assert [m["position"] for m in movements] == [1, 2, 3, 4, 5, 6]
    assert "Prélude" in movements[0]["title"]
    assert "Allemande" in movements[1]["title"] and "Courante" in movements[2]["title"]
    assert movements[1]["duration"] == 260  # the median of 250, 260 and 270
    assert interpretations.infer_movements_from_releases([], work, identifier=identifier) == []
    store.close()


def test_historical_composers_are_never_credited_as_performers(isolated_runtime):
    store = catalogue.get_catalogue_store()
    work = store.get_work("work:beethoven-symphony-5")
    assert work is not None
    historical = store.historical_composer_names()
    assert historical, "composers who died before recording existed are known"
    album = {
        "title": "Beethoven & Mozart: Symphonies",
        "contributors": [
            {"name": "Ludwig van Beethoven"},
            {"name": "Wolfgang Amadeus Mozart"},
            {"name": "Carlos Kleiber"},
            {"name": "Wiener Philharmoniker"},
        ],
    }
    performers = interpretations.extract_performers(album, [], work["composer"], work, historical_composers=historical)
    names = {p["name"] for p in performers}
    assert "Carlos Kleiber" in names
    assert "Wolfgang Amadeus Mozart" not in names
    assert "Ludwig van Beethoven" not in names
    store.close()
