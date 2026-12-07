"""Tests for C7 Deezer interpretation grouping, role derivation, and reissue merging."""

from __future__ import annotations

from shared.classic import catalogue, interpretations


def test_performer_role_derivation_and_reissue_merging(isolated_runtime, monkeypatch):
    store = catalogue.get_catalogue_store()
    work = store.get_work("work:beethoven-symphony-5", lang="en")
    assert work is not None
    comp = work["composer"] or {}

    monkeypatch.setattr(
        "shared.providers.deezer.search_tracks_page",
        lambda q, limit=100, index=0: {
            "data": [
                {
                    "id": 1001,
                    "title": "Beethoven: Symphony No. 5 in C Minor, Op. 67: I. Allegro con brio",
                    "album": {"id": 5001, "title": "Beethoven: Symphonies Nos. 5 & 7"},
                },
                {
                    "id": 2001,
                    "title": "Beethoven: Symphony No. 5 in C Minor, Op. 67: I. Allegro con brio",
                    "album": {"id": 5002, "title": "DG 125th Anniversary - Kleiber"},
                },
                {
                    "id": 3001,
                    "title": "Beethoven: Symphony No. 5 in C Minor, Op. 67: I. Allegro con brio",
                    "album": {"id": 5003, "title": "Best Classics Ever — 50 Masterpieces"},
                },
            ]
        } if index == 0 else {"data": []},
    )

    albums = {
        "5001": {
            "id": 5001,
            "title": "Beethoven: Symphonies Nos. 5 & 7",
            "label": "Deutsche Grammophon",
            "release_date": "1975-05-01",
            "cover_medium": "https://img.example/5001.jpg",
            "nb_tracks": 8,
            "contributors": [
                {"id": 1, "name": "Ludwig van Beethoven"},
                {"id": 2, "name": "Carlos Kleiber"},
                {"id": 3, "name": "Wiener Philharmoniker"},
            ],
        },
        "5002": {
            "id": 5002,
            "title": "DG 125th Anniversary - Kleiber",
            "label": "Deutsche Grammophon",
            "release_date": "2023-01-01",
            "nb_tracks": 8,
            "contributors": [
                {"id": 1, "name": "Ludwig van Beethoven"},
                {"id": 2, "name": "Carlos Kleiber"},
                {"id": 3, "name": "Wiener Philharmoniker"},
            ],
        },
        "5003": {
            "id": 5003,
            "title": "Best Classics Ever — 50 Masterpieces",
            "label": "Budget",
            "release_date": "2010-01-01",
            "nb_tracks": 50,
            "contributors": [{"id": 9, "name": "Various Artists"}],
        },
    }
    tracks_by_album = {
        "5001": [
            {"id": 1001, "title": "Symphony No. 5, Op. 67: I. Allegro con brio", "duration": 439, "isrc": "DEF057401100", "track_position": 1},
            {"id": 1002, "title": "Symphony No. 5, Op. 67: II. Andante con moto", "duration": 594, "isrc": "DEF057401200", "track_position": 2},
            {"id": 1003, "title": "Symphony No. 5, Op. 67: III. Scherzo", "duration": 308, "isrc": "DEF057401300", "track_position": 3},
            {"id": 1004, "title": "Symphony No. 5, Op. 67: IV. Allegro", "duration": 660, "isrc": "DEF057401400", "track_position": 4},
        ],
        "5002": [
            {"id": 2001, "title": "Symphony No. 5, Op. 67: I. Allegro con brio", "duration": 440, "isrc": "DEF057401100", "track_position": 1},
            {"id": 2002, "title": "Symphony No. 5, Op. 67: II. Andante con moto", "duration": 595, "isrc": "DEF057401200", "track_position": 2},
            {"id": 2003, "title": "Symphony No. 5, Op. 67: III. Scherzo", "duration": 309, "isrc": "DEF057401300", "track_position": 3},
            {"id": 2004, "title": "Symphony No. 5, Op. 67: IV. Allegro", "duration": 661, "isrc": "DEF057401400", "track_position": 4},
        ],
        "5003": [
            {"id": 3001, "title": "Symphony No. 5, Op. 67: I. Allegro con brio", "duration": 450, "isrc": "ZZZ0001", "track_position": 1},
        ],
    }

    monkeypatch.setattr("shared.providers.deezer.album", lambda aid: albums[str(aid)])
    monkeypatch.setattr("shared.providers.deezer.album_tracks", lambda aid: {"data": tracks_by_album[str(aid)]})
    monkeypatch.setattr(
        "shared.providers.openopus.lookup_performer_roles",
        lambda names: {"Carlos Kleiber": "conductor"},
    )

    payload = interpretations.fetch_work_interpretations(work, comp, catalogue=store, force_refresh=True)
    recs = payload["recordings"]
    assert len(recs) == 2

    kleiber_rec = recs[0]
    assert kleiber_rec["completeness"] == "complete"
    assert kleiber_rec["reissue_count"] == 2
    assert kleiber_rec["year"] == 1975
    roles = {p["name"]: p["role"] for p in kleiber_rec["performers"]}
    assert roles["Carlos Kleiber"] == "conductor"
    assert roles["Wiener Philharmoniker"] == "orchestra"
    assert "Ludwig van Beethoven" not in roles

    comp_rec = recs[1]
    assert comp_rec["is_compilation"] is True
    assert comp_rec["is_excerpt"] is True

    # Cached fast read & performer lookup
    cached = interpretations.fetch_work_interpretations(work, comp, catalogue=store, force_refresh=False)
    assert cached["cached"] is True

    kleiber_pid = kleiber_rec["performers"][0]["id"]
    perf_detail = store.get_performer(kleiber_pid)
    assert perf_detail is not None
    assert len(perf_detail["appearances"]) >= 1
    store.close()


def test_role_heuristics_cover_choir_ensemble_and_soloist():
    assert interpretations._classify_performer_role("Collegium Vocale Choir", has_ensemble_present=False, work_genre="mass", openopus_roles={}) == "choir"
    assert interpretations._classify_performer_role("Emerson String Quartet", has_ensemble_present=False, work_genre="chamber", openopus_roles={}) == "ensemble"
    assert interpretations._classify_performer_role("Berliner Philharmoniker", has_ensemble_present=False, work_genre="symphony", openopus_roles={}) == "orchestra"
    assert interpretations._classify_performer_role("Yo-Yo Ma", has_ensemble_present=False, work_genre="concerto", openopus_roles={"Yo-Yo Ma": "cello"}) == "soloist"
